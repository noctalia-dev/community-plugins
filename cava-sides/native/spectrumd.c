/*
 * cava-spectrum - native frame renderer and pixel-stream server for the
 * Cava Wallpaper Noctalia plugin.
 *
 * Reads spectrum values from a cava child process, draws the bar visualizer
 * into RGBA shared-memory buffers, and serves those frames over the Noctalia
 * ui.pixelStream companion protocol (SOCK_SEQPACKET + memfd buffers). The
 * Noctalia layer entry is the only consumer; all geometry, colours, capture
 * and timing live here.
 */

#define _GNU_SOURCE

#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_BARS 512
#define MAX_RAW 4096
#define MAX_CLIENTS 16
#define MAX_FRAME_PIXELS 4194304U
#define MAX_FRAME_SIDE 4096
#define PIXEL_STREAM_VERSION 1U
#define CAVA_CONF_DEBOUNCE 0.30
#define RUNTIME_POLL 0.08
#define CONF_POLL 0.08

typedef struct {
  double r, g, b;
} Color;

typedef struct {
  int width, height;
  int bars;
  double fill, opacity, radius, gain;
  double bottom_margin, side_margin, max_height;
  double silence_level, cooldown_percent;
  int peaks, mirror, paused;
  Color primary, container;
} Config;

typedef struct {
  int fd;
  bool hello;
  bool pending;
  bool sent_any;
  uint64_t last_sent_seq;
  int memfd;
  uint8_t *map;
  size_t maplen;
  int buf_w, buf_h;
} Client;

static Config cfg;
static Client clients[MAX_CLIENTS];
static int server_fd = -1;
static char *socket_path = NULL;
static dev_t socket_dev = 0;
static ino_t socket_ino = 0;
static uint64_t runtime_sig = 0;
static bool have_runtime_sig = false;

static double levels[MAX_BARS];
static double peaks[MAX_BARS];
static double raw_values[MAX_RAW];
static int levels_len = 0;
static bool idle = true;
static uint64_t frame_seq = 0;

static char line_buf[65536];
static size_t line_len = 0;
static bool line_discard = false;

static pid_t cava_pid = -1;
static int cava_fd = -1;
static double next_cava_at = 0.0;
static char *cava_conf_path = NULL;
static uint64_t cava_conf_sig = 0;
static bool have_cava_conf_sig = false;
static double conf_dirty_since = 0.0;
static double last_cava_error_log = 0.0;

static volatile sig_atomic_t stop_requested = 0;

static double now_s(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (double)ts.tv_sec + (double)ts.tv_nsec / 1e9;
}

static void on_signal(int signo) {
  (void)signo;
  stop_requested = 1;
}

static void log_line(const char *fmt, ...) {
  char buffer[1024];
  va_list args;
  va_start(args, fmt);
  vsnprintf(buffer, sizeof(buffer), fmt, args);
  va_end(args);
  fprintf(stdout, "# %s\n", buffer);
  fflush(stdout);
}

static double clampd(double value, double lo, double hi) {
  if (value < lo) return lo;
  if (value > hi) return hi;
  return value;
}

static int clampi(int value, int lo, int hi) {
  if (value < lo) return lo;
  if (value > hi) return hi;
  return value;
}

static Color mix_color(Color from, Color to, double t) {
  double f = clampd(t, 0.0, 1.0);
  Color out;
  out.r = from.r + (to.r - from.r) * f;
  out.g = from.g + (to.g - from.g) * f;
  out.b = from.b + (to.b - from.b) * f;
  return out;
}

static int parse_hex_color(const char *text, Color *out) {
  if (text == NULL || text[0] != '#' || strlen(text) < 7) {
    return 0;
  }
  int values[3];
  for (int i = 0; i < 3; i++) {
    int hi = -1, lo = -1;
    char a = text[1 + i * 2];
    char b = text[2 + i * 2];
    if (a >= '0' && a <= '9') hi = a - '0';
    else if (a >= 'a' && a <= 'f') hi = a - 'a' + 10;
    else if (a >= 'A' && a <= 'F') hi = a - 'A' + 10;
    if (b >= '0' && b <= '9') lo = b - '0';
    else if (b >= 'a' && b <= 'f') lo = b - 'a' + 10;
    else if (b >= 'A' && b <= 'F') lo = b - 'A' + 10;
    if (hi < 0 || lo < 0) {
      return 0;
    }
    values[i] = hi * 16 + lo;
  }
  out->r = values[0] / 255.0;
  out->g = values[1] / 255.0;
  out->b = values[2] / 255.0;
  return 1;
}

static void set_defaults(Config *c) {
  memset(c, 0, sizeof(*c));
  c->width = 1920;
  c->height = 368;
  c->bars = 160;
  c->fill = 0.5;
  c->opacity = 85;
  c->radius = 4;
  c->gain = 10;
  c->bottom_margin = 0;
  c->side_margin = 0;
  c->max_height = 360;
  c->silence_level = 1.2;
  c->cooldown_percent = 0.25;
  c->peaks = 1;
  c->mirror = 1;
  c->paused = 0;
  c->primary.r = 0x8f / 255.0;
  c->primary.g = 0xd8 / 255.0;
  c->primary.b = 0xff / 255.0;
  c->container.r = 0x2b / 255.0;
  c->container.g = 0x4c / 255.0;
  c->container.b = 0x66 / 255.0;
}

static uint64_t stat_signature(const struct stat *st) {
  uint64_t sec = (uint64_t)st->st_mtim.tv_sec;
  uint64_t nsec = (uint64_t)st->st_mtim.tv_nsec;
  uint64_t size = (uint64_t)st->st_size;
  uint64_t ino = (uint64_t)st->st_ino;
  return (sec * 1000000007ULL) ^ (nsec * 1000003ULL) ^ (ino * 2654435761ULL) ^ size;
}

static bool config_equal(const Config *a, const Config *b) {
  return a->width == b->width && a->height == b->height && a->bars == b->bars
      && a->fill == b->fill && a->opacity == b->opacity && a->radius == b->radius
      && a->gain == b->gain && a->bottom_margin == b->bottom_margin
      && a->side_margin == b->side_margin && a->max_height == b->max_height
      && a->silence_level == b->silence_level
      && a->cooldown_percent == b->cooldown_percent
      && a->peaks == b->peaks && a->mirror == b->mirror && a->paused == b->paused
      && a->primary.r == b->primary.r && a->primary.g == b->primary.g
      && a->primary.b == b->primary.b && a->container.r == b->container.r
      && a->container.g == b->container.g && a->container.b == b->container.b;
}

/* ── Runtime config file ───────────────────────────────────────────────── */

static char *trim(char *text) {
  while (*text == ' ' || *text == '\t' || *text == '\r' || *text == '\n') text++;
  size_t len = strlen(text);
  while (len > 0 && (text[len - 1] == ' ' || text[len - 1] == '\t'
      || text[len - 1] == '\r' || text[len - 1] == '\n')) {
    text[--len] = '\0';
  }
  return text;
}

static int parse_runtime(const char *path, Config *next) {
  FILE *file = fopen(path, "rb");
  if (file == NULL) {
    return 0;
  }
  char buffer[8192];
  size_t got = fread(buffer, 1, sizeof(buffer) - 1, file);
  fclose(file);
  buffer[got] = '\0';

  int width = next->width;
  int height = next->height;
  char *cursor = buffer;
  while (cursor != NULL && *cursor != '\0') {
    char *line = cursor;
    char *nl = strchr(cursor, '\n');
    if (nl != NULL) {
      *nl = '\0';
      cursor = nl + 1;
    } else {
      cursor = NULL;
    }
    line = trim(line);
    if (*line == '\0' || *line == '#') {
      continue;
    }
    char *eq = strchr(line, '=');
    if (eq == NULL) {
      continue;
    }
    *eq = '\0';
    char *key = trim(line);
    char *value = trim(eq + 1);
    if (strcmp(key, "width") == 0) {
      width = atoi(value);
    } else if (strcmp(key, "height") == 0) {
      height = atoi(value);
    } else if (strcmp(key, "bars") == 0) {
      next->bars = clampi(atoi(value), 20, 320);
    } else if (strcmp(key, "fill") == 0) {
      next->fill = clampd(strtod(value, NULL), 0.1, 1.0);
    } else if (strcmp(key, "opacity") == 0) {
      next->opacity = clampd(strtod(value, NULL), 5.0, 100.0);
    } else if (strcmp(key, "radius") == 0) {
      next->radius = clampd(strtod(value, NULL), 0.0, 20.0);
    } else if (strcmp(key, "gain") == 0) {
      next->gain = clampd(strtod(value, NULL), 1.0, 40.0);
    } else if (strcmp(key, "bottom_margin") == 0) {
      next->bottom_margin = clampd(strtod(value, NULL), 0.0, 300.0);
    } else if (strcmp(key, "side_margin") == 0) {
      next->side_margin = clampd(strtod(value, NULL), 0.0, 400.0);
    } else if (strcmp(key, "max_height") == 0) {
      next->max_height = clampd(strtod(value, NULL), 60.0, 800.0);
    } else if (strcmp(key, "silence_level") == 0) {
      next->silence_level = clampd(strtod(value, NULL), 0.0, 10.0);
    } else if (strcmp(key, "cooldown_percent") == 0) {
      next->cooldown_percent = clampd(strtod(value, NULL), 0.0, 0.9);
    } else if (strcmp(key, "peaks") == 0) {
      next->peaks = atoi(value) != 0;
    } else if (strcmp(key, "mirror") == 0) {
      next->mirror = atoi(value) != 0;
    } else if (strcmp(key, "paused") == 0) {
      next->paused = atoi(value) != 0;
    } else if (strcmp(key, "primary") == 0) {
      Color color;
      if (parse_hex_color(value, &color)) {
        next->primary = color;
      }
    } else if (strcmp(key, "container") == 0) {
      Color color;
      if (parse_hex_color(value, &color)) {
        next->container = color;
      }
    }
  }

  width = clampi(width, 1, MAX_FRAME_SIDE);
  height = clampi(height, 1, MAX_FRAME_SIDE);
  if ((uint64_t)width * (uint64_t)height > MAX_FRAME_PIXELS) {
    width = clampi((int)(MAX_FRAME_PIXELS / (uint32_t)height), 16, MAX_FRAME_SIDE);
  }
  next->width = width;
  next->height = height;
  return 1;
}

/* ── Cava child process ────────────────────────────────────────────────── */

static void reset_levels(void) {
  levels_len = 0;
  idle = false;
  memset(levels, 0, sizeof(levels));
  memset(peaks, 0, sizeof(peaks));
}

static void close_cava_pipe(void) {
  if (cava_fd >= 0) {
    close(cava_fd);
    cava_fd = -1;
  }
  line_len = 0;
  line_discard = false;
}

static void stop_cava(void) {
  if (cava_pid > 0) {
    kill(cava_pid, SIGTERM);
    double deadline = now_s() + 0.3;
    for (;;) {
      int status = 0;
      pid_t result = waitpid(cava_pid, &status, WNOHANG);
      if (result == cava_pid || result < 0) {
        break;
      }
      if (now_s() >= deadline) {
        kill(cava_pid, SIGKILL);
        waitpid(cava_pid, &status, 0);
        break;
      }
      struct timespec pause = { 0, 5000000L };
      nanosleep(&pause, NULL);
    }
    cava_pid = -1;
  }
  close_cava_pipe();
  reset_levels();
}

static int spawn_cava(const char *conf_path) {
  int pipe_fds[2];
  if (pipe2(pipe_fds, O_CLOEXEC) != 0) {
    return -1;
  }
  pid_t parent = getpid();
  pid_t pid = fork();
  if (pid < 0) {
    close(pipe_fds[0]);
    close(pipe_fds[1]);
    return -1;
  }
  if (pid == 0) {
    prctl(PR_SET_PDEATHSIG, SIGTERM);
    if (getppid() != parent) {
      _exit(0);
    }
    dup2(pipe_fds[1], STDOUT_FILENO);
    int devnull = open("/dev/null", O_RDWR);
    if (devnull >= 0) {
      dup2(devnull, STDIN_FILENO);
      dup2(devnull, STDERR_FILENO);
      if (devnull > STDERR_FILENO) {
        close(devnull);
      }
    }
    close(pipe_fds[0]);
    close(pipe_fds[1]);
    execlp("cava", "cava", "-p", conf_path, (char *)NULL);
    _exit(127);
  }
  close(pipe_fds[1]);
  int flags = fcntl(pipe_fds[0], F_GETFL, 0);
  if (flags >= 0) {
    fcntl(pipe_fds[0], F_SETFL, flags | O_NONBLOCK);
  }
  cava_fd = pipe_fds[0];
  cava_pid = pid;
  line_len = 0;
  line_discard = false;
  reset_levels();
  return 0;
}

/* ── Spectrum processing ───────────────────────────────────────────────── */

static void process_cava_line(void) {
  line_buf[line_len] = '\0';
  line_len = 0;

  int raw_count = 0;
  char *cursor = line_buf;
  while (*cursor != '\0' && raw_count < MAX_RAW) {
    while (*cursor == ' ' || *cursor == '\t' || *cursor == ';' || *cursor == '\r') {
      cursor++;
    }
    if (*cursor == '\0') {
      break;
    }
    char *end = NULL;
    double value = strtod(cursor, &end);
    if (end == cursor) {
      cursor++;
      continue;
    }
    if (value < 0.0) value = 0.0;
    if (value > 100.0) value = 100.0;
    raw_values[raw_count++] = value;
    cursor = end;
  }
  if (raw_count == 0) {
    return;
  }

  int buckets = clampi(cfg.bars, 1, MAX_BARS);
  double values[MAX_BARS];
  for (int i = 0; i < buckets; i++) {
    values[i] = 0.0;
  }

  if (raw_count >= 4) {
    int bins = raw_count / 2;
    if (bins > MAX_RAW / 2) {
      bins = MAX_RAW / 2;
    }
    double asc[MAX_RAW / 2];
    for (int j = 0; j < bins; j++) {
      int k = bins - 1 - j;
      asc[j] = (raw_values[k] + raw_values[bins + k]) * 0.5;
    }
    int slots = cfg.mirror ? (buckets + 1) / 2 : buckets;
    if (slots < 1) {
      slots = 1;
    }
    for (int l = 0; l < slots; l++) {
      int from = (int)((long long)l * bins / slots);
      int to = (int)((long long)(l + 1) * bins / slots);
      if (to < from + 1) {
        to = from + 1;
      }
      double sum = 0.0;
      int count = 0;
      for (int j = from; j < to && j < bins; j++) {
        sum += asc[j];
        count++;
      }
      double value = count > 0 ? sum / count : 0.0;
      if (l < buckets) {
        values[l] = value;
      }
      if (cfg.mirror && buckets - 1 - l >= 0 && buckets - 1 - l < buckets) {
        values[buckets - 1 - l] = value;
      }
    }
  }

  double gain = cfg.gain < 0.05 ? 0.05 : cfg.gain;
  double gate = cfg.silence_level < 0.0 ? 0.0 : cfg.silence_level;
  for (int i = 0; i < buckets; i++) {
    values[i] = values[i] < gate ? 0.0 : fmin(100.0, values[i] * gain);
  }

  double cooldown = clampd(cfg.cooldown_percent, 0.0, 0.95);
  bool continued = (levels_len == buckets);
  double next_levels[MAX_BARS];
  double next_peaks[MAX_BARS];
  bool any_active = false;
  for (int i = 0; i < buckets; i++) {
    double prev_level = continued ? levels[i] : 0.0;
    double prev_peak = continued ? peaks[i] : 0.0;
    next_levels[i] = fmax(values[i], prev_level * (1.0 - cooldown));
    next_peaks[i] = fmax(values[i], prev_peak - 1.2);
    if (next_levels[i] > 0.01 || next_peaks[i] > 0.01) {
      any_active = true;
    }
  }

  if (!any_active && idle && levels_len == buckets) {
    return;
  }

  memcpy(levels, next_levels, sizeof(double) * (size_t)buckets);
  memcpy(peaks, next_peaks, sizeof(double) * (size_t)buckets);
  levels_len = buckets;
  idle = !any_active;
  frame_seq++;
}

/* ── Rendering ─────────────────────────────────────────────────────────── */

static inline void blend_pixel(uint8_t *pixels, int width, int height, int x, int y,
                               Color color, double alpha) {
  if (x < 0 || x >= width || y < 0 || y >= height || alpha <= 0.0) {
    return;
  }
  if (alpha > 1.0) alpha = 1.0;
  uint8_t *p = pixels + ((size_t)y * (size_t)width + (size_t)x) * 4;
  double da = p[3] / 255.0;
  if (da <= 0.0) {
    p[0] = (uint8_t)(clampd(color.r, 0.0, 1.0) * 255.0 + 0.5);
    p[1] = (uint8_t)(clampd(color.g, 0.0, 1.0) * 255.0 + 0.5);
    p[2] = (uint8_t)(clampd(color.b, 0.0, 1.0) * 255.0 + 0.5);
    p[3] = (uint8_t)(alpha * 255.0 + 0.5);
    return;
  }
  double sr = clampd(color.r, 0.0, 1.0);
  double sg = clampd(color.g, 0.0, 1.0);
  double sb = clampd(color.b, 0.0, 1.0);
  double dr = p[0] / 255.0;
  double dg = p[1] / 255.0;
  double db = p[2] / 255.0;
  double out_a = alpha + da * (1.0 - alpha);
  if (out_a <= 0.0) {
    p[0] = p[1] = p[2] = p[3] = 0;
    return;
  }
  double out_r = (sr * alpha + dr * da * (1.0 - alpha)) / out_a;
  double out_g = (sg * alpha + dg * da * (1.0 - alpha)) / out_a;
  double out_b = (sb * alpha + db * da * (1.0 - alpha)) / out_a;
  p[0] = (uint8_t)(clampd(out_r, 0.0, 1.0) * 255.0 + 0.5);
  p[1] = (uint8_t)(clampd(out_g, 0.0, 1.0) * 255.0 + 0.5);
  p[2] = (uint8_t)(clampd(out_b, 0.0, 1.0) * 255.0 + 0.5);
  p[3] = (uint8_t)(clampd(out_a, 0.0, 1.0) * 255.0 + 0.5);
}

/* Horizontal span of a rounded rectangle on the row whose center is yc. */
static void rounded_span(double x, double w, double h, double r, double yc,
                         double *x_left, double *x_right) {
  double left = x;
  double right = x + w;
  if (r > 0.0) {
    double dy = 0.0;
    if (yc < r) {
      dy = r - yc;
    } else if (yc > h - r) {
      dy = yc - (h - r);
    }
    if (dy > 0.0) {
      double inside = r * r - dy * dy;
      double dx = r - sqrt(inside > 0.0 ? inside : 0.0);
      left = x + dx;
      right = x + w - dx;
    }
  }
  *x_left = left;
  *x_right = right;
}

static void draw_bar(uint8_t *pixels, int width, int height, double x, double y,
                     double w, double h, double radius, Color tip, Color mid,
                     Color base, double alpha) {
  if (h <= 0.0 || w <= 0.0 || alpha <= 0.0) {
    return;
  }
  double r = radius;
  if (r > w * 0.5) r = w * 0.5;
  if (r > h * 0.5) r = h * 0.5;
  int y_start = (int)floor(y);
  int y_end = (int)ceil(y + h);
  if (y_start < 0) y_start = 0;
  if (y_end > height) y_end = height;
  for (int py = y_start; py < y_end; py++) {
    double row_top = fmax((double)py, y);
    double row_bottom = fmin((double)py + 1.0, y + h);
    if (row_bottom <= row_top) {
      continue;
    }
    double vertical = row_bottom - row_top;
    double yc = (row_top + row_bottom) * 0.5;
    double local = clampd((yc - y) / h, 0.0, 1.0);
    Color color;
    if (local <= 0.45) {
      color = mix_color(tip, mid, local / 0.45);
    } else {
      color = mix_color(mid, base, (local - 0.45) / 0.55);
    }
    double left, right;
    rounded_span(x, w, h, r, yc - y, &left, &right);
    if (right <= left) {
      continue;
    }
    int px_start = (int)floor(left);
    int px_end = (int)ceil(right);
    if (px_start < 0) px_start = 0;
    if (px_end > width) px_end = width;
    for (int px = px_start; px < px_end; px++) {
      double cov_x = fmin((double)px + 1.0, right) - fmax((double)px, left);
      if (cov_x <= 0.0) {
        continue;
      }
      if (cov_x > 1.0) cov_x = 1.0;
      blend_pixel(pixels, width, height, px, py, color, alpha * cov_x * vertical);
    }
  }
}

static void draw_cap(uint8_t *pixels, int width, int height, double x, double y,
                     double w, double h, double radius, Color color, double alpha) {
  if (h <= 0.0 || w <= 0.0 || alpha <= 0.0) {
    return;
  }
  double r = radius;
  if (r > w * 0.5) r = w * 0.5;
  if (r > h * 0.5) r = h * 0.5;
  int y_start = (int)floor(y);
  int y_end = (int)ceil(y + h);
  if (y_start < 0) y_start = 0;
  if (y_end > height) y_end = height;
  for (int py = y_start; py < y_end; py++) {
    double row_top = fmax((double)py, y);
    double row_bottom = fmin((double)py + 1.0, y + h);
    if (row_bottom <= row_top) {
      continue;
    }
    double vertical = row_bottom - row_top;
    double yc = (row_top + row_bottom) * 0.5;
    double left, right;
    rounded_span(x, w, h, r, yc - y, &left, &right);
    if (right <= left) {
      continue;
    }
    int px_start = (int)floor(left);
    int px_end = (int)ceil(right);
    if (px_start < 0) px_start = 0;
    if (px_end > width) px_end = width;
    for (int px = px_start; px < px_end; px++) {
      double cov_x = fmin((double)px + 1.0, right) - fmax((double)px, left);
      if (cov_x <= 0.0) {
        continue;
      }
      if (cov_x > 1.0) cov_x = 1.0;
      blend_pixel(pixels, width, height, px, py, color, alpha * cov_x * vertical);
    }
  }
}

static void render_frame(uint8_t *pixels, int width, int height) {
  memset(pixels, 0, (size_t)width * (size_t)height * 4);

  int buckets = clampi(cfg.bars, 1, MAX_BARS);
  double side = cfg.side_margin < 0.0 ? 0.0 : cfg.side_margin;
  double usable = (double)width - side * 2.0;
  if (usable < 1.0) usable = 1.0;
  double pitch = usable / (double)buckets;
  double fill = clampd(cfg.fill, 0.1, 1.0);
  double bar_w = pitch * fill;
  if (bar_w < 1.0) bar_w = 1.0;
  double inset = (pitch - bar_w) * 0.5;
  double base_y = (double)height - cfg.bottom_margin;
  double max_h = fmin(cfg.max_height, fmax(0.0, base_y - 4.0));
  double alpha = clampd(cfg.opacity / 100.0, 0.0, 1.0);
  double radius = cfg.radius < 0.0 ? 0.0 : cfg.radius;

  Color white = { 1.0, 1.0, 1.0 };
  Color cap_color = mix_color(cfg.primary, white, 0.45);
  double cap_alpha = fmin(1.0, alpha * 1.25);

  for (int i = 0; i < buckets; i++) {
    double centre_t = 1.0 - fabs(((double)i + 0.5) / (double)buckets * 2.0 - 1.0);
    Color base = mix_color(cfg.container, cfg.primary, 0.05 + 0.10 * centre_t);
    Color tip = mix_color(cfg.container, cfg.primary, 0.40 + 0.60 * centre_t);
    Color mid = mix_color(base, tip, 0.62);

    double level = (i < levels_len ? levels[i] : 0.0) / 100.0;
    level = clampd(level, 0.0, 1.0);
    double bar_height = fmax(1.5, max_h * level);
    double x = side + (double)i * pitch + inset;
    double y = base_y - bar_height;
    draw_bar(pixels, width, height, x, y, bar_w, bar_height, radius, tip, mid, base, alpha);

    if (cfg.peaks) {
      double peak_level = (i < levels_len ? peaks[i] : 0.0) / 100.0;
      peak_level = clampd(peak_level, 0.0, 1.0);
      if (peak_level > 0.01) {
        double cap_h = fmax(1.5, fmin(3.5, bar_w * 0.38));
        double cap_y = fmax(1.0, base_y - max_h * peak_level - cap_h);
        draw_cap(pixels, width, height, x, cap_y, bar_w, cap_h, cap_h * 0.5, cap_color, cap_alpha);
      }
    }
  }
}

/* ── Pixel-stream server ───────────────────────────────────────────────── */

static int send_buffer_message(Client *client, int memfd, int width, int height) {
  uint32_t message[4] = { 1U, 0U, (uint32_t)width, (uint32_t)height };
  struct iovec iov = { .iov_base = message, .iov_len = sizeof(message) };
  char control[CMSG_SPACE(sizeof(int))];
  memset(control, 0, sizeof(control));
  struct msghdr msg;
  memset(&msg, 0, sizeof(msg));
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control;
  msg.msg_controllen = sizeof(control);
  struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg);
  cmsg->cmsg_level = SOL_SOCKET;
  cmsg->cmsg_type = SCM_RIGHTS;
  cmsg->cmsg_len = CMSG_LEN(sizeof(int));
  memcpy(CMSG_DATA(cmsg), &memfd, sizeof(int));
  ssize_t sent = sendmsg(client->fd, &msg, MSG_NOSIGNAL);
  return sent == (ssize_t)sizeof(message) ? 0 : -1;
}

static int send_frame_message(Client *client) {
  uint32_t message[2] = { 2U, 0U };
  ssize_t sent = send(client->fd, message, sizeof(message), MSG_NOSIGNAL);
  return sent == (ssize_t)sizeof(message) ? 0 : -1;
}

static void disconnect_client(Client *client) {
  if (client->fd >= 0) {
    close(client->fd);
  }
  client->fd = -1;
  if (client->map != NULL && client->map != MAP_FAILED) {
    munmap(client->map, client->maplen);
  }
  client->map = NULL;
  client->maplen = 0;
  if (client->memfd >= 0) {
    close(client->memfd);
  }
  client->memfd = -1;
  client->hello = false;
  client->pending = false;
  client->sent_any = false;
  client->last_sent_seq = 0;
  client->buf_w = 0;
  client->buf_h = 0;
}

/* Return 0 when no frame is due, 1 when sent, -1 when the client died. */
static int try_send(Client *client) {
  if (!client->pending) {
    return 0;
  }
  if (client->sent_any && frame_seq <= client->last_sent_seq) {
    return 0;
  }
  int width = cfg.width;
  int height = cfg.height;
  size_t size = (size_t)width * (size_t)height * 4;

  bool needs_buffer = client->map == NULL || client->buf_w != width || client->buf_h != height;
  if (needs_buffer) {
    int memfd = memfd_create("cava-spectrum", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (memfd < 0) {
      return -1;
    }
    if (ftruncate(memfd, (off_t)size) != 0) {
      close(memfd);
      return -1;
    }
    if (fcntl(memfd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_SEAL) != 0) {
      close(memfd);
      return -1;
    }
    uint8_t *map = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, memfd, 0);
    if (map == MAP_FAILED) {
      close(memfd);
      return -1;
    }
    render_frame(map, width, height);
    if (send_buffer_message(client, memfd, width, height) != 0) {
      munmap(map, size);
      close(memfd);
      return -1;
    }
    if (client->map != NULL && client->map != MAP_FAILED) {
      munmap(client->map, client->maplen);
    }
    if (client->memfd >= 0) {
      close(client->memfd);
    }
    client->memfd = memfd;
    client->map = map;
    client->maplen = size;
    client->buf_w = width;
    client->buf_h = height;
  } else {
    render_frame(client->map, width, height);
  }

  if (send_frame_message(client) != 0) {
    return -1;
  }
  client->sent_any = true;
  client->last_sent_seq = frame_seq;
  client->pending = false;
  return 1;
}

static void flush_pending(void) {
  for (int i = 0; i < MAX_CLIENTS; i++) {
    Client *client = &clients[i];
    if (client->fd >= 0 && client->pending) {
      if (try_send(client) < 0) {
        disconnect_client(client);
      }
    }
  }
}

/* Return 0 while healthy (even without a full message yet), -1 on protocol error. */
static int read_client_messages(Client *client) {
  for (;;) {
    uint32_t message[2];
    struct iovec iov = { .iov_base = message, .iov_len = sizeof(message) };
    char control[CMSG_SPACE(sizeof(int) * 4)];
    struct msghdr msg;
    memset(&msg, 0, sizeof(msg));
    msg.msg_iov = &iov;
    msg.msg_iovlen = 1;
    msg.msg_control = control;
    msg.msg_controllen = sizeof(control);
    ssize_t got = recvmsg(client->fd, &msg, MSG_DONTWAIT | MSG_CMSG_CLOEXEC);
    if (got < 0) {
      if (errno == EINTR) {
        continue;
      }
      if (errno == EAGAIN || errno == EWOULDBLOCK) {
        return 0;
      }
      return -1;
    }
    if (got == 0) {
      return -1;
    }

    bool has_ancillary = false;
    for (struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg); cmsg != NULL; cmsg = CMSG_NXTHDR(&msg, cmsg)) {
      has_ancillary = true;
      if (cmsg->cmsg_level == SOL_SOCKET && cmsg->cmsg_type == SCM_RIGHTS) {
        size_t data_len = cmsg->cmsg_len - CMSG_LEN(0);
        int count = (int)(data_len / sizeof(int));
        int *fds = (int *)CMSG_DATA(cmsg);
        for (int i = 0; i < count; i++) {
          if (fds[i] >= 0) close(fds[i]);
        }
      }
    }
    if (got != (ssize_t)sizeof(message) || has_ancillary
        || (msg.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) != 0) {
      return -1;
    }

    if (!client->hello) {
      if (message[0] != 1U || message[1] != PIXEL_STREAM_VERSION) {
        return -1;
      }
      client->hello = true;
      continue;
    }

    if (message[0] == 2U && message[1] == 0U) {
      client->pending = true;
      if (try_send(client) < 0) {
        return -1;
      }
      continue;
    }
    return -1;
  }
}

static void accept_clients(void) {
  for (;;) {
    int fd = accept4(server_fd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
    if (fd < 0) {
      if (errno == EINTR) continue;
      return;
    }
    struct ucred credentials;
    socklen_t cred_len = sizeof(credentials);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &credentials, &cred_len) != 0
        || credentials.uid != geteuid()) {
      close(fd);
      continue;
    }
    int slot = -1;
    for (int i = 0; i < MAX_CLIENTS; i++) {
      if (clients[i].fd < 0) {
        slot = i;
        break;
      }
    }
    if (slot < 0) {
      close(fd);
      continue;
    }
    Client *client = &clients[slot];
    memset(client, 0, sizeof(*client));
    client->fd = fd;
    client->memfd = -1;
    client->pending = false;
  }
}

/* ── File watchers and periodic work ───────────────────────────────────── */

static void apply_runtime(Config *next, double now) {
  Config old = cfg;
  if (old.width != next->width || old.height != next->height || old.bars != next->bars) {
    if (old.bars != next->bars) {
      reset_levels();
    }
  }
  cfg = *next;
  if (old.paused != cfg.paused) {
    if (cfg.paused) {
      stop_cava();
    } else {
      next_cava_at = now;
    }
  }
  if (!config_equal(&old, &cfg)) {
    frame_seq++;
    flush_pending();
  }
}

static void check_runtime_file(const char *path, double now) {
  struct stat st;
  if (stat(path, &st) != 0) {
    return;
  }
  uint64_t signature = stat_signature(&st);
  if (have_runtime_sig && signature == runtime_sig) {
    return;
  }
  runtime_sig = signature;
  have_runtime_sig = true;
  Config next = cfg;
  if (parse_runtime(path, &next)) {
    apply_runtime(&next, now);
  }
}

static void read_cava_output(void) {
  char buffer[8192];
  for (;;) {
    ssize_t got = read(cava_fd, buffer, sizeof(buffer));
    if (got < 0) {
      if (errno == EINTR) continue;
      if (errno == EAGAIN || errno == EWOULDBLOCK) return;
      close_cava_pipe();
      return;
    }
    if (got == 0) {
      close_cava_pipe();
      return;
    }
    for (ssize_t i = 0; i < got; i++) {
      char ch = buffer[i];
      if (ch == '\n') {
        if (!line_discard) {
          process_cava_line();
        }
        line_len = 0;
        line_discard = false;
      } else if (line_discard) {
        continue;
      } else if (line_len + 1 < sizeof(line_buf)) {
        line_buf[line_len++] = ch;
      } else {
        line_discard = true;
        line_len = 0;
      }
    }
  }
}

static void setup_socket(const char *path) {
  unlink(path);
  server_fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_NONBLOCK | SOCK_CLOEXEC, 0);
  if (server_fd < 0) {
    perror("socket");
    exit(1);
  }
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof(addr));
  addr.sun_family = AF_UNIX;
  if (strlen(path) >= sizeof(addr.sun_path)) {
    fprintf(stderr, "socket path too long\n");
    exit(1);
  }
  strcpy(addr.sun_path, path);
  if (bind(server_fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
    perror("bind");
    exit(1);
  }
  chmod(path, 0600);
  struct stat st;
  if (lstat(path, &st) == 0) {
    socket_dev = st.st_dev;
    socket_ino = st.st_ino;
  }
  if (listen(server_fd, 8) != 0) {
    perror("listen");
    exit(1);
  }
  socket_path = strdup(path);
}

static void cleanup(void) {
  stop_cava();
  for (int i = 0; i < MAX_CLIENTS; i++) {
    if (clients[i].fd >= 0) {
      disconnect_client(&clients[i]);
    }
  }
  if (server_fd >= 0) {
    close(server_fd);
  }
  if (socket_path != NULL) {
    struct stat st;
    if (lstat(socket_path, &st) == 0 && st.st_dev == socket_dev && st.st_ino == socket_ino) {
      unlink(socket_path);
    }
    free(socket_path);
  }
  free(cava_conf_path);
}

int main(int argc, char **argv) {
  const char *runtime_path = NULL;
  const char *socket_arg = NULL;
  for (int i = 1; i + 1 < argc; i += 2) {
    if (strcmp(argv[i], "--socket") == 0) {
      socket_arg = argv[i + 1];
    } else if (strcmp(argv[i], "--cava-conf") == 0) {
      cava_conf_path = strdup(argv[i + 1]);
    } else if (strcmp(argv[i], "--runtime") == 0) {
      runtime_path = argv[i + 1];
    } else {
      fprintf(stderr, "unknown argument: %s\n", argv[i]);
      return 2;
    }
  }
  if (socket_arg == NULL || cava_conf_path == NULL || runtime_path == NULL) {
    fprintf(stderr, "usage: cava-spectrum --socket PATH --cava-conf PATH --runtime PATH\n");
    return 2;
  }

  signal(SIGPIPE, SIG_IGN);
  signal(SIGTERM, on_signal);
  signal(SIGINT, on_signal);
  signal(SIGHUP, on_signal);

  for (int i = 0; i < MAX_CLIENTS; i++) {
    clients[i].fd = -1;
    clients[i].memfd = -1;
  }
  set_defaults(&cfg);
  reset_levels();
  setup_socket(socket_arg);

  double now = now_s();
  check_runtime_file(runtime_path, now);
  if (!cfg.paused) {
    next_cava_at = now;
  }
  double next_runtime_check = now + RUNTIME_POLL;
  double next_conf_check = now + CONF_POLL;
  double next_waitpid_check = now + 0.2;

  struct pollfd pfds[2 + MAX_CLIENTS];
  int poll_kind[2 + MAX_CLIENTS];
  int poll_index[2 + MAX_CLIENTS];

  while (!stop_requested) {
    int count = 0;
    pfds[count].fd = server_fd;
    pfds[count].events = POLLIN;
    pfds[count].revents = 0;
    poll_kind[count] = 0;
    poll_index[count] = -1;
    count++;
    if (cava_fd >= 0) {
      pfds[count].fd = cava_fd;
      pfds[count].events = POLLIN;
      pfds[count].revents = 0;
      poll_kind[count] = 1;
      poll_index[count] = -1;
      count++;
    }
    for (int i = 0; i < MAX_CLIENTS; i++) {
      if (clients[i].fd >= 0) {
        pfds[count].fd = clients[i].fd;
        pfds[count].events = POLLIN;
        pfds[count].revents = 0;
        poll_kind[count] = 2;
        poll_index[count] = i;
        count++;
      }
    }

    int ready = poll(pfds, (nfds_t)count, 20);
    if (ready < 0 && errno != EINTR) {
      break;
    }
    if (ready > 0) {
      for (int i = 0; i < count; i++) {
        if (pfds[i].revents == 0) {
          continue;
        }
        if (poll_kind[i] == 0) {
          accept_clients();
        } else if (poll_kind[i] == 1) {
          read_cava_output();
        } else {
          Client *client = &clients[poll_index[i]];
          if (read_client_messages(client) < 0) {
            disconnect_client(client);
          }
        }
      }
      flush_pending();
    }

    now = now_s();

    if (now >= next_runtime_check) {
      next_runtime_check = now + RUNTIME_POLL;
      check_runtime_file(runtime_path, now);
    }

    if (now >= next_conf_check) {
      next_conf_check = now + CONF_POLL;
      struct stat st;
      if (stat(cava_conf_path, &st) == 0) {
        uint64_t signature = stat_signature(&st);
        if (!have_cava_conf_sig) {
          have_cava_conf_sig = true;
          cava_conf_sig = signature;
        } else if (signature != cava_conf_sig) {
          cava_conf_sig = signature;
          conf_dirty_since = now;
        }
      }
      if (conf_dirty_since > 0.0 && cfg.paused) {
        conf_dirty_since = 0.0;
      }
      if (conf_dirty_since > 0.0 && now - conf_dirty_since >= CAVA_CONF_DEBOUNCE) {
        conf_dirty_since = 0.0;
        stop_cava();
        next_cava_at = now;
        frame_seq++;
        flush_pending();
      }
    }

    if (now >= next_waitpid_check) {
      next_waitpid_check = now + 0.2;
      if (cava_pid > 0) {
        int status = 0;
        pid_t result = waitpid(cava_pid, &status, WNOHANG);
        if (result == cava_pid) {
          cava_pid = -1;
          close_cava_pipe();
          reset_levels();
          frame_seq++;
          flush_pending();
          next_cava_at = now + 1.0;
          if (WIFEXITED(status) && WEXITSTATUS(status) != 0 && now - last_cava_error_log > 10.0) {
            last_cava_error_log = now;
            log_line("cava exited with status %d", WEXITSTATUS(status));
          }
        }
      }
    }

    if (!cfg.paused && cava_pid < 0 && cava_fd < 0 && now >= next_cava_at) {
      if (spawn_cava(cava_conf_path) != 0) {
        next_cava_at = now + 1.0;
      }
    }
  }

  cleanup();
  return 0;
}
