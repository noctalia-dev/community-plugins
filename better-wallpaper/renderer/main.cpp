// One persistent OpenGL ES context per monitor. Both players render into
// offscreen textures, so changing a file never unmaps the wallpaper surface.
#include <algorithm>
#include <array>
#include <clocale>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <epoxy/egl.h>
#include <epoxy/gl.h>
#include <filesystem>
#include <gdk/wayland/gdkwayland.h>
#include <gtk/gtk.h>
#include <gtk4-layer-shell.h>
#include <json-c/json.h>
#include <map>
#include <memory>
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <random>
#include <stdexcept>
#include <string>
#include <vector>
using namespace std;
using Json = shared_ptr<json_object>;
Json readJson(const string &path) {
  return Json(json_object_from_file(path.c_str()), json_object_put);
}
json_object *get(json_object *o, const char *key) {
  return json_object_object_get(o, key);
}
string str(json_object *o, const char *key) {
  auto p = json_object_get_string(get(o, key));
  return p ? p : "";
}
double number(json_object *o, const char *key) {
  return json_object_get_double(get(o, key));
}
bool flag(json_object *o, const char *key) {
  return json_object_get_boolean(get(o, key));
}
void require(bool ok, const string &error) {
  if (!ok)
    throw runtime_error(error);
}
GLuint compile(GLenum type, const string &source) {
  GLuint shader = glCreateShader(type);
  auto raw = source.c_str();
  glShaderSource(shader, 1, &raw, nullptr);
  glCompileShader(shader);
  GLint ok;
  glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
  if (!ok) {
    char log[4096];
    glGetShaderInfoLog(shader, sizeof(log), nullptr, log);
    throw runtime_error(log);
  }
  return shader;
}
struct Texture {
  GLuint id = 0, fbo = 0;
  int width = 0, height = 0;
  void allocate(int w, int h, const void *pixels = nullptr) {
    if (!id) {
      glGenTextures(1, &id);
      glGenFramebuffers(1, &fbo);
    }
    width = w;
    height = h;
    glBindTexture(GL_TEXTURE_2D, id);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE,
                 pixels);
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                           id, 0);
    require(glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE,
            "invalid framebuffer");
  }
  void release() {
    glDeleteFramebuffers(1, &fbo);
    glDeleteTextures(1, &id);
    id = fbo = 0;
  }
};
struct Shaders {
  map<string, GLuint> programs;
  GLuint vao = 0, vbo = 0;
  void init(const string &path) {
    auto data = readJson(path);
    require(data != nullptr, "missing shader bundle");
    GLuint vertex = compile(GL_VERTEX_SHADER, str(data.get(), "vertex"));
    auto effects = get(data.get(), "effects");
    json_object_object_foreach(effects, name, fragment) {
      GLuint program = glCreateProgram();
      GLuint shader =
          compile(GL_FRAGMENT_SHADER,
                  str(data.get(), "prefix") + json_object_get_string(fragment));
      glAttachShader(program, vertex);
      glAttachShader(program, shader);
      glBindAttribLocation(program, 0, "a_position");
      glLinkProgram(program);
      GLint ok;
      glGetProgramiv(program, GL_LINK_STATUS, &ok);
      require(ok, name);
      glDeleteShader(shader);
      programs[name] = program;
    }
    glDeleteShader(vertex);
    const float quad[] = {0, 0, 1, 0, 0, 1, 1, 1};
    glGenVertexArrays(1, &vao);
    glBindVertexArray(vao);
    glGenBuffers(1, &vbo);
    glBindBuffer(GL_ARRAY_BUFFER, vbo);
    glBufferData(GL_ARRAY_BUFFER, sizeof(quad), quad, GL_STATIC_DRAW);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 0, nullptr);
    glBindVertexArray(0);
  }
  void draw(const Texture &a, const Texture &b, float progress,
            json_object *job, int w, int h, bool flip = false) {
    string effect = progress >= 1 ? "fade" : str(job, "effect");
    GLuint program = programs.at(programs.contains(effect) ? effect : "fade");
    glUseProgram(program);
    glBindVertexArray(vao);
    glViewport(0, 0, w, h);
    glDisable(GL_BLEND);
    glDisable(GL_SCISSOR_TEST);
    glDisable(GL_DEPTH_TEST);
    auto loc = [&](const char *name) {
      return glGetUniformLocation(program, name);
    };
    auto scalar = [&](const char *name, float value) {
      glUniform1f(loc(name), value);
    };
    glUniform2f(loc("u_surface_size"), w, h);
    glUniform2f(loc("u_quad_size"), w, h);
    const float transform[] = {
        1, 0, 0, 0, flip ? -1.f : 1.f, 0, 0, flip ? float(h) : 0.f, 1};
    glUniformMatrix3fv(loc("u_transform"), 1, GL_FALSE, transform);
    const int mode = number(job, "mode");
    for (int i = 0; i < 2; i++) {
      const Texture &t = i ? b : a;
      glActiveTexture(GL_TEXTURE0 + i);
      glBindTexture(GL_TEXTURE_2D, t.id);
      for (auto axis : {GL_TEXTURE_WRAP_S, GL_TEXTURE_WRAP_T})
        glTexParameteri(GL_TEXTURE_2D, axis,
                        mode == 4 ? GL_REPEAT : GL_CLAMP_TO_EDGE);
      glUniform1i(loc(i ? "u_source2" : "u_source1"), i);
      scalar(i ? "u_imageWidth2" : "u_imageWidth1",
             t.width == 1 && t.height == 1 ? w : t.width);
      scalar(i ? "u_imageHeight2" : "u_imageHeight1",
             t.width == 1 && t.height == 1 ? h : t.height);
    }
    GdkRGBA color{0, 0, 0, 1};
    gdk_rgba_parse(&color, str(job, "fill").c_str());
    glUniform4f(loc("u_fillColor"), color.red, color.green, color.blue, 1);
    scalar("u_fillMode", mode);
    scalar("u_progress", progress);
    scalar("u_screenWidth", w);
    scalar("u_screenHeight", h);
    glUniform2f(loc("u_spanOffset"), number(job, "x"), number(job, "y"));
    glUniform2f(loc("u_spanMonitorSize"), number(job, "width"),
                number(job, "height"));
    glUniform2f(loc("u_spanTotalSize"), number(job, "totalWidth"),
                number(job, "totalHeight"));
    scalar("u_smoothness", number(job, "smoothness"));
    scalar("u_aspectRatio", float(w) / h);
    minstd_rand rng(number(job, "seed"));
    auto random = [&](float low, float high) {
      return uniform_real_distribution<float>(low, high)(rng);
    };
    scalar("u_centerX", random(.2, .8));
    scalar("u_centerY", random(.2, .8));
    scalar("u_direction", floor(random(0, 4)));
    scalar("u_angle", random(0, 360));
    scalar("u_stripeCount", round(random(4, 24)));
    scalar("u_cellSize", effect == "diamond"
                             ? random(.0345, .069)
                             : random(.02, effect == "pixel" ? .05 : .06));
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    glBindVertexArray(0);
    glActiveTexture(GL_TEXTURE0);
    glUseProgram(0);
  }
};

struct Player {
  mpv_handle *handle = nullptr;
  mpv_render_context *context = nullptr;
  Texture frame;
  int64_t w = 0, h = 0;
  string requested;
  bool loaded = false, ready = false, failed = false;
  void pause(bool value) {
    int paused = value;
    mpv_set_property_async(handle, 0, "pause", MPV_FORMAT_FLAG, &paused);
  }
  void init(json_object *job, void (*wake)(void *), void *data) {
    handle = mpv_create();
    require(handle, "mpv_create failed");
    auto option = [&](const char *name, const char *value) {
      mpv_set_option_string(handle, name, value);
    };
    option("config", "no");
    option("terminal", "no");
    option("vo", "libmpv");
    option("idle", "yes");
    option("keep-open", "yes");
    option("image-display-duration", "inf");
    option("loop-file", "inf");
    option("hwdec", flag(job, "hardware") ? "auto" : "no");
    option("audio", flag(job, "mute") ? "no" : "auto");
    int argc = 0;
    char **argv = nullptr;
    if (g_shell_parse_argv(str(job, "options").c_str(), &argc, &argv,
                           nullptr)) {
      for (int i = 0; i < argc; i++) {
        string token = argv[i];
        if (token.starts_with("--"))
          token.erase(0, 2);
        auto pos = token.find('=');
        if (pos != string::npos)
          option(token.substr(0, pos).c_str(), token.substr(pos + 1).c_str());
        else if (token.starts_with("no-"))
          option(token.substr(3).c_str(), "no");
        else
          option(token.c_str(), "yes");
      }
      g_strfreev(argv);
    }
    option("pause", "yes");
    option("keepaspect", "no");
    require(mpv_initialize(handle) >= 0, "mpv_initialize failed");
    mpv_opengl_init_params gl{[](void *, const char *name) -> void * {
                                return reinterpret_cast<void *>(
                                    eglGetProcAddress(name));
                              },
                              nullptr};
    auto display = gdk_display_get_default();
    auto wl = display && GDK_IS_WAYLAND_DISPLAY(display)
                  ? gdk_wayland_display_get_wl_display(display)
                  : nullptr;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
        {wl ? MPV_RENDER_PARAM_WL_DISPLAY : MPV_RENDER_PARAM_INVALID, wl},
        {MPV_RENDER_PARAM_INVALID, nullptr}};
    require(mpv_render_context_create(&context, handle, params) >= 0,
            "mpv GL initialization failed");
    mpv_set_wakeup_callback(handle, wake, data);
    mpv_render_context_set_update_callback(context, wake, data);
  }
  void stop() {
    const char *cmd[] = {"stop", nullptr};
    mpv_command_async(handle, 0, cmd);
    loaded = ready = false;
  }
  void load(const string &path, double position = 0) {
    requested = path;
    pause(true);
    loaded = ready = failed = false;
    string options = "start=" + to_string(position);
    const char *cmd[] = {"loadfile", path.c_str(),    "replace",
                         "0",        options.c_str(), nullptr};
    require(mpv_command_async(handle, 0, cmd) >= 0, "loadfile failed");
  }
  void update(int outputWidth, int outputHeight, int mode) {
    while (auto *event = mpv_wait_event(handle, 0)) {
      if (event->event_id == MPV_EVENT_NONE)
        break;
      if (event->event_id == MPV_EVENT_VIDEO_RECONFIG)
        ready = false;
      if (event->event_id == MPV_EVENT_START_FILE)
        loaded = failed = false;
      if (event->event_id == MPV_EVENT_FILE_LOADED) {
        char *playing = mpv_get_property_string(handle, "path");
        loaded = playing && requested == playing;
        mpv_free(playing);
        if (loaded)
          failed = false;
      }
      if (event->event_id == MPV_EVENT_END_FILE &&
          static_cast<mpv_event_end_file *>(event->data)->reason ==
              MPV_END_FILE_REASON_ERROR)
        failed = true;
    }
    if (!loaded)
      return;
    if (!(mpv_render_context_update(context) & MPV_RENDER_UPDATE_FRAME))
      return;
    if (!ready) {
      mpv_get_property(handle, "dwidth", MPV_FORMAT_INT64, &w);
      mpv_get_property(handle, "dheight", MPV_FORMAT_INT64, &h);
    }
    if (w <= 0 || h <= 0)
      return;
    double scale = min({1., 4096. / w, 4096. / h});
    // Keep native pixel coordinates for center, tile and multi-monitor span.
    if (mode >= 1 && mode <= 3 && outputWidth > 0 && outputHeight > 0) {
      double sx = double(outputWidth) / w, sy = double(outputHeight) / h;
      scale = min(scale, mode == 2 ? min(sx, sy) : max(sx, sy));
    }
    int width = max(1, int(round(w * scale))),
        height = max(1, int(round(h * scale)));
    if (!frame.id || frame.width != width || frame.height != height)
      frame.allocate(width, height);
    mpv_opengl_fbo fbo{int(frame.fbo), width, height, GL_RGBA8};
    int flip = 0, block = 0;
    mpv_render_param params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block},
        {MPV_RENDER_PARAM_INVALID, nullptr}};
    ready = mpv_render_context_render(context, params) >= 0;
  }
  void close() {
    if (context) {
      mpv_render_context_set_update_callback(context, nullptr, nullptr);
      mpv_render_context_free(context);
    }
    if (handle) {
      mpv_set_wakeup_callback(handle, nullptr, nullptr);
      mpv_terminate_destroy(handle);
    }
    frame.release();
  }
};

struct Renderer {
  Shaders shaders;
  Player players[2];
  Texture poster;
  int front = 0;
  bool active = false, pending = false;
  string current, target;
  Json job;
  gint64 start = 0, deadline = 0;
  void init(const string &bundle, Json config, void (*wake)(void *),
            void *data) {
    shaders.init(bundle);
    for (auto &p : players)
      p.init(config.get(), wake, data);
  }
  string original;
  bool seamless = false;
  bool suspended = false;
  double savedTime = 0;
  void suspend() {
    if (!active || suspended || current.starts_with("color:"))
      return;
    savedTime = 0;
    mpv_get_property(players[front].handle, "time-pos", MPV_FORMAT_DOUBLE,
                     &savedTime);
    for (auto &p : players)
      p.stop();
    pending = false;
    poster.release();
    suspended = true;
    printf("BW_DECODER released\n");
    fflush(stdout);
  }
  void select(Json config) {
    job = config;
    auto path = str(job.get(), "path");
    if (flag(job.get(), "release") && active &&
        !current.starts_with("color:")) {
      suspend();
      return;
    }
    if (path == target && !suspended)
      return;
    double resume = suspended && current == path ? savedTime : 0;
    seamless =
        active && !original.empty() && original == str(job.get(), "original");
    if (seamless && !suspended)
      mpv_get_property(players[front].handle, "time-pos", MPV_FORMAT_DOUBLE,
                       &resume);
    if (suspended)
      current.clear();
    suspended = false;
    if (!active && flag(job.get(), "startup")) {
      unsigned char black[] = {0, 0, 0, 255};
      players[front].frame.allocate(1, 1, black);
      active = true;
      current = "color:#000000";
    }
    target = path;
    start = 0;
    poster.release();
    auto &back = players[1 - front];
    pending = target != current;
    if (!pending) {
      const char *stop[] = {"stop", nullptr};
      mpv_command_async(back.handle, 0, stop);
      return;
    }
    deadline = g_get_monotonic_time() + 15000000;
    if (path.starts_with("color:#")) {
      const char *stop[] = {"stop", nullptr};
      mpv_command_async(back.handle, 0, stop);
      GdkRGBA c{};
      gdk_rgba_parse(&c, path.c_str() + 6);
      unsigned char pixel[] = {static_cast<unsigned char>(c.red * 255 + .5),
                               static_cast<unsigned char>(c.green * 255 + .5),
                               static_cast<unsigned char>(c.blue * 255 + .5),
                               255};
      back.frame.allocate(1, 1, pixel);
      back.ready = true;
      back.failed = false;
    } else {
      back.load(path, resume);
      auto file = str(job.get(), "poster");
      if (active && !seamless && !file.empty()) {
        if (auto image = gdk_pixbuf_new_from_file(file.c_str(), nullptr)) {
          auto rgba = gdk_pixbuf_add_alpha(image, false, 0, 0, 0);
          poster.allocate(gdk_pixbuf_get_width(rgba),
                          gdk_pixbuf_get_height(rgba),
                          gdk_pixbuf_get_pixels(rgba));
          g_object_unref(rgba);
          g_object_unref(image);
        }
      }
    }
  }
  bool render(GLuint fbo, int w, int h) {
    auto &a = players[front], &b = players[1 - front];
    if (active && !suspended && !current.empty() &&
        !current.starts_with("color:"))
      a.update(w, h, number(job.get(), "mode"));
    if (pending && !target.starts_with("color:"))
      b.update(w, h, number(job.get(), "mode"));
    auto now = g_get_monotonic_time();
    if (pending && (b.failed || (!b.ready && now > deadline))) {
      fprintf(stderr, "Cannot load %s\n", target.c_str());
      pending = false;
      target = current;
      poster.release();
    }
    glBindFramebuffer(GL_FRAMEBUFFER, fbo);
    if (pending && (b.ready || poster.id)) {
      if (!start)
        start = now;
      double duration = seamless ? 0 : number(job.get(), "duration") * 1000;
      float progress =
          active && duration > 0 ? min(1., (now - start) / duration) : 1.;
      if (progress < 1 || !b.ready) {
        shaders.draw(a.frame, b.ready ? b.frame : poster, progress, job.get(),
                     w, h);
        return true;
      }
      if (active) {
        a.stop();
        a.frame.release();
      }
      front = 1 - front;
      current = target;
      original = str(job.get(), "original");
      pending = false;
      active = true;
      poster.release();
      if (!current.starts_with("color:")) {
        if (flag(job.get(), "video")) {
          char *decoder = mpv_get_property_string(b.handle, "hwdec-current");
          printf("BW_DECODER %s\n",
                 decoder && string(decoder) != "no" ? decoder : "software");
          fflush(stdout);
          mpv_free(decoder);
        }
        b.pause(flag(job.get(), "paused"));
        if (flag(job.get(), "release"))
          suspend();
      }
    }
    if (active)
      shaders.draw(players[front].frame, players[front].frame, 1, job.get(), w,
                   h);
    else {
      glClearColor(0, 0, 0, 1);
      glClear(GL_COLOR_BUFFER_BIT);
    }
    return pending;
  }
};
struct App {
  Renderer renderer;
  GtkGLArea *area;
  string file, bundle;
  GMainLoop *loop = g_main_loop_new(nullptr, false);
  bool dirty = true, initialized = false;
  gint queued = 0;
  gint64 waitingSince = 0;
  bool throttled = false;
  static gboolean checkFrames(void *data) {
    auto self = static_cast<App *>(data);
    auto &r = self->renderer;
    if (self->waitingSince && !self->throttled && r.active && !r.suspended &&
        flag(r.job.get(), "video") && !flag(r.job.get(), "paused") &&
        g_get_monotonic_time() - self->waitingSince > 1500000) {
      // The compositor stopped scheduling this surface (e.g. display off).
      r.players[r.front].pause(true);
      self->throttled = true;
    }
    return G_SOURCE_CONTINUE;
  }
  static void wake(void *data) {
    auto self = static_cast<App *>(data);
    if (g_atomic_int_compare_and_exchange(&self->queued, 0, 1))
      g_idle_add(
          [](void *data) -> gboolean {
            auto self = static_cast<App *>(data);
            g_atomic_int_set(&self->queued, 0);
            if (!self->waitingSince)
              self->waitingSince = g_get_monotonic_time();
            gtk_gl_area_queue_render(self->area);
            return G_SOURCE_REMOVE;
          },
          data);
  }
  void draw() {
    waitingSince = 0;
    if (throttled) {
      throttled = false;
      dirty = true;
    }
    GLint fbo, viewport[4];
    glGetIntegerv(GL_FRAMEBUFFER_BINDING, &fbo);
    glGetIntegerv(GL_VIEWPORT, viewport);
    if (dirty) {
      dirty = false;
      auto job = readJson(file);
      if (!job)
        return;
      if (flag(job.get(), "quit")) {
        g_main_loop_quit(loop);
        return;
      }
      if (!initialized) {
        renderer.init(bundle, job, wake, this);
        initialized = true;
      }
      if (renderer.active && !renderer.current.starts_with("color:"))
        renderer.players[renderer.front].pause(flag(job.get(), "paused"));
      renderer.select(job);
    }
    if (renderer.render(fbo, viewport[2], viewport[3]))
      wake(this);
  }
  void run(string connector) {
    gtk_init();
    setlocale(LC_NUMERIC, "C"); // libmpv requires dot decimal separators.
    require(gtk_layer_is_supported(), "layer shell unavailable");
    auto win = GTK_WINDOW(gtk_window_new());
    gtk_layer_init_for_window(win);
    gtk_layer_set_namespace(
        win, "noctalia-plugin:zigzag/better-wallpaper:background");
    auto monitors = gdk_display_get_monitors(gdk_display_get_default());
    bool found = false;
    for (unsigned i = 0; i < g_list_model_get_n_items(monitors); i++) {
      auto m = GDK_MONITOR(g_list_model_get_item(monitors, i));
      if (gdk_monitor_get_connector(m) &&
          connector == gdk_monitor_get_connector(m)) {
        gtk_layer_set_monitor(win, m);
        found = true;
      }
      g_object_unref(m);
    }
    require(found, "output unavailable");
    gtk_layer_set_layer(win, GTK_LAYER_SHELL_LAYER_BACKGROUND);
    for (int i = 0; i < 4; i++)
      gtk_layer_set_anchor(win, GtkLayerShellEdge(i), true);
    gtk_layer_set_exclusive_zone(win, -1);
    area = GTK_GL_AREA(gtk_gl_area_new());
    gtk_gl_area_set_allowed_apis(area, GDK_GL_API_GLES);
    gtk_gl_area_set_required_version(area, 3, 0);
    gtk_gl_area_set_auto_render(area, false);
    gtk_window_set_child(win, GTK_WIDGET(area));
    g_signal_connect(
        area, "render",
        G_CALLBACK(+[](GtkGLArea *, GdkGLContext *, App *self) -> gboolean {
          try {
            self->draw();
          } catch (const exception &e) {
            fprintf(stderr, "%s\n", e.what());
            g_main_loop_quit(self->loop);
          }
          return true;
        }),
        this);
    auto source = g_file_new_for_path(file.c_str());
    auto monitor =
        g_file_monitor_file(source, G_FILE_MONITOR_NONE, nullptr, nullptr);
    require(monitor, "cannot watch requests");
    g_file_monitor_set_rate_limit(monitor, 0);
    g_signal_connect(
        monitor, "changed",
        G_CALLBACK(+[](GFileMonitor *, GFile *, GFile *, GFileMonitorEvent,
                       App *self) {
          auto config = readJson(self->file);
          if (config && flag(config.get(), "quit")) {
            g_main_loop_quit(self->loop);
            return;
          }
          // Occluded surfaces may never receive a frame callback.
          if (config && self->initialized && flag(config.get(), "paused")) {
            self->renderer.players[self->renderer.front].pause(true);
            if (flag(config.get(), "release")) {
              gtk_gl_area_make_current(self->area);
              self->renderer.suspend();
            }
          }
          self->dirty = true;
          wake(self);
        }),
        this);
    gtk_widget_realize(GTK_WIDGET(win));
    auto region = cairo_region_create();
    gdk_surface_set_input_region(gtk_native_get_surface(GTK_NATIVE(win)),
                                 region);
    cairo_region_destroy(region);
    g_timeout_add_seconds(1, checkFrames, this);
    gtk_window_present(win);
    g_main_loop_run(loop);
    gtk_gl_area_make_current(area);
    for (auto &p : renderer.players)
      p.close();
  }
};
int main(int argc, char **argv) {
  try {
    require(
        argc >= 4,
        "usage: bw-renderer OUTPUT REQUEST SHADERS | --test SHADERS FILE...");
    if (string(argv[1]) == "--test") {
      setenv("EGL_PLATFORM", "surfaceless", 1);
      auto display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
      require(eglInitialize(display, nullptr, nullptr), "EGL initialization");
      EGLint attrs[] = {EGL_SURFACE_TYPE, EGL_PBUFFER_BIT, EGL_RENDERABLE_TYPE,
                        EGL_OPENGL_ES3_BIT, EGL_NONE};
      EGLConfig cfg;
      EGLint count;
      require(eglChooseConfig(display, attrs, &cfg, 1, &count) && count,
              "EGL config");
      EGLint size[] = {EGL_WIDTH, 64, EGL_HEIGHT, 64, EGL_NONE},
             ver[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};
      auto surface = eglCreatePbufferSurface(display, cfg, size);
      auto context = eglCreateContext(display, cfg, EGL_NO_CONTEXT, ver);
      require(eglMakeCurrent(display, surface, surface, context),
              "EGL context");
      Renderer r;
      Json job(json_tokener_parse(
                   R"({"duration":80,"mute":true,"mode":1,"effect":"fade"})"),
               json_object_put);
      r.init(argv[2], job, [](void *) {}, nullptr);
      for (int i = 3; i < argc; i++) {
        json_object_object_add(job.get(), "path",
                               json_object_new_string(argv[i]));
        r.select(job);
        while (r.render(0, 64, 64))
          g_usleep(5000);
        require(r.current == argv[i], "failed to switch");
        unsigned char pixel[4];
        glReadPixels(32, 32, 1, 1, GL_RGBA, GL_UNSIGNED_BYTE, pixel);
        printf("%s %d %d %d\n", argv[i], pixel[0], pixel[1], pixel[2]);
        require(glGetError() == GL_NO_ERROR, "GL error");
      }
      // Rapid replacements must never promote a stale frame.
      auto before = r.current;
      for (auto path : array<const char *, 3>{"/missing-bw-media", argv[3],
                                              "/missing-bw-media-2"}) {
        json_object_object_add(job.get(), "path", json_object_new_string(path));
        r.select(job);
      }
      while (r.render(0, 64, 64))
        g_usleep(5000);
      require(r.current == before,
              "failed selection replaced the front buffer");
      for (auto &p : r.players)
        p.close();
    } else {
      App app;
      app.file = argv[2];
      app.bundle = argv[3];
      app.run(argv[1]);
    }
  } catch (const exception &e) {
    fprintf(stderr, "%s\n", e.what());
    return 1;
  }
}
