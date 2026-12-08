#define _GNU_SOURCE
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <dirent.h>
#include <sys/stat.h>
#include <unistd.h>
#include "sqlite_reader.h"
#include <libgen.h>
#include <ctype.h>
#include <time.h>

#define MAX_GAMES 4096
#define MAX_STR 1024
#define MAX_PATH 8192
#define MAX_RUN_CMD 4096
#define CACHE_VERSION 3

typedef struct {
    char id[MAX_STR];
    char name[MAX_STR];
    char runner[MAX_STR];
    char cover[MAX_PATH];
    char cover_url[MAX_PATH];
    char run_command[MAX_RUN_CMD];
    char slug[MAX_STR];
    long long last_played;
} Game;

typedef struct {
    Game *games;
    int count;
    int capacity;
} GameArray;

GameArray ga = {0};

void init_games() {
    ga.capacity = MAX_GAMES;
    ga.games = calloc(ga.capacity, sizeof(Game));
    ga.count = 0;
}

void free_games() {
    free(ga.games);
    ga.games = NULL;
    ga.count = 0;
    ga.capacity = 0;
}

int game_exists(const char *name) {
    for (int i = 0; i < ga.count; i++) {
        if (strcasecmp(ga.games[i].name, name) == 0) return 1;
    }
    return 0;
}

/* Timestamps outside 2000-01-01 .. tomorrow are junk (Steam stores 86400 in
 * some legacy entries), so they are treated as "never played". */
static long long sane_timestamp(long long ts) {
    long long now = (long long)time(NULL);
    if (ts < 946684800LL || ts > now + 86400) return 0;
    return ts;
}

/* Steam app id -> last played, merged from every user's localconfig.vdf on
 * this machine. */
#define MAX_STEAM_TIMES 8192
typedef struct {
    char appid[32];
    long long ts;
} SteamTime;

static SteamTime steam_times[MAX_STEAM_TIMES];
static int steam_times_count = 0;

static void steam_time_add(const char *appid, long long ts) {
    if (!appid || !appid[0]) return;
    ts = sane_timestamp(ts);
    if (ts == 0) return;
    for (int i = 0; i < steam_times_count; i++) {
        if (strcmp(steam_times[i].appid, appid) == 0) {
            if (ts > steam_times[i].ts) steam_times[i].ts = ts;
            return;
        }
    }
    if (steam_times_count >= MAX_STEAM_TIMES) return;
    snprintf(steam_times[steam_times_count].appid,
             sizeof(steam_times[0].appid), "%s", appid);
    steam_times[steam_times_count].ts = ts;
    steam_times_count++;
}

static long long steam_time_get(const char *appid) {
    if (!appid) return 0;
    for (int i = 0; i < steam_times_count; i++) {
        if (strcmp(steam_times[i].appid, appid) == 0) return steam_times[i].ts;
    }
    return 0;
}

void add_game(const char *id, const char *name, const char *runner,
              const char *cover, const char *cover_url, const char *run_command, const char *slug,
              long long last_played) {
    if (ga.count >= ga.capacity) return;
    Game *g = &ga.games[ga.count++];
    strncpy(g->id, id, MAX_STR - 1);
    strncpy(g->name, name, MAX_STR - 1);
    strncpy(g->runner, runner, MAX_STR - 1);
    strncpy(g->cover, cover ? cover : "", MAX_PATH - 1);
    strncpy(g->cover_url, cover_url ? cover_url : "", MAX_PATH - 1);
    strncpy(g->run_command, run_command ? run_command : "", MAX_RUN_CMD - 1);
    strncpy(g->slug, slug ? slug : "", MAX_STR - 1);
    g->last_played = sane_timestamp(last_played);
}

void print_json_escaped(const char *s) {
    for (; *s; s++) {
        if (*s == '"' || *s == '\\') putchar('\\');
        putchar(*s);
    }
}

void print_json() {
    printf("[\n");
    for (int i = 0; i < ga.count; i++) {
        Game *g = &ga.games[i];
        printf("  {\n");
        printf("    \"id\": \"");
        print_json_escaped(g->id);
        printf("\",\n");
        printf("    \"name\": \"");
        print_json_escaped(g->name);
        printf("\",\n");
        printf("    \"runner\": \"");
        print_json_escaped(g->runner);
        printf("\",\n");
        printf("    \"cover\": \"");
        print_json_escaped(g->cover);
        printf("\",\n");
        printf("    \"cover_url\": \"");
        print_json_escaped(g->cover_url);
        printf("\",\n");
        printf("    \"run_command\": \"");
        print_json_escaped(g->run_command);
        printf("\",\n");
        printf("    \"slug\": \"");
        print_json_escaped(g->slug);
        printf("\",\n");
        printf("    \"last_played\": %lld\n", g->last_played);
        printf("  }%s\n", i < ga.count - 1 ? "," : "");
    }
    printf("]\n");
}

char *get_home() {
    char *home = getenv("HOME");
    return home ? home : "";
}

char *get_xdg_data_home() {
    char *xdg = getenv("XDG_DATA_HOME");
    if (xdg && xdg[0]) return xdg;
    static char buf[MAX_PATH];
    snprintf(buf, sizeof(buf), "%s/.local/share", get_home());
    return buf;
}

char *get_xdg_config_home() {
    char *xdg = getenv("XDG_CONFIG_HOME");
    if (xdg && xdg[0]) return xdg;
    static char buf[MAX_PATH];
    snprintf(buf, sizeof(buf), "%s/.config", get_home());
    return buf;
}

char *get_xdg_cache_home() {
    char *xdg = getenv("XDG_CACHE_HOME");
    if (xdg) return xdg;
    static char buf[MAX_PATH];
    snprintf(buf, sizeof(buf), "%s/.cache", get_home());
    return buf;
}

int file_exists(const char *path) {
    struct stat st;
    return stat(path, &st) == 0;
}

/* Steam keeps the per-user play history next to the client, not inside the
 * library folders, and the path differs between native, ~/.steam symlinked and
 * Flatpak installs. */
static int steam_userdata_roots(char roots[][MAX_PATH], int max) {
    int count = 0;
    const char *home = get_home();
    const char *data_home = get_xdg_data_home();

    if (home[0] && count + 2 < max) {
        snprintf(roots[count++], MAX_PATH, "%s/.local/share/Steam/userdata", home);
        snprintf(roots[count++], MAX_PATH, "%s/.steam/root/userdata", home);
        snprintf(roots[count++], MAX_PATH, "%s/.var/app/com.valvesoftware.Steam/.local/share/Steam/userdata", home);
    }
    if (data_home[0] && count < max) {
        snprintf(roots[count++], MAX_PATH, "%s/Steam/userdata", data_home);
    }
    return count;
}

/* localconfig.vdf is a text VDF: walk it line by line, remember the key of every
 * open object and pick up "LastPlayed" entries whose parent object is an appid. */
static void steam_parse_localconfig(const char *path) {
    FILE *f = fopen(path, "r");
    if (!f) return;

    char line[4096];
    char stack[64][64];
    int depth = 0;
    char pending[256] = "";

    while (fgets(line, sizeof(line), f)) {
        char *s = line;
        while (*s == ' ' || *s == '\t') s++;
        size_t l = strlen(s);
        while (l > 0 && (s[l - 1] == ' ' || s[l - 1] == '\t' ||
                         s[l - 1] == '\n' || s[l - 1] == '\r')) s[--l] = '\0';
        if (l == 0) continue;

        if (strcmp(s, "{") == 0) {
            if (depth < 64) snprintf(stack[depth], sizeof(stack[0]), "%s", pending);
            depth++;
            pending[0] = '\0';
            continue;
        }
        if (strcmp(s, "}") == 0) {
            if (depth > 0) depth--;
            pending[0] = '\0';
            continue;
        }
        if (s[0] != '"') continue;

        char key[256];
        char *p = s + 1;
        char *e = strchr(p, '"');
        if (!e) continue;
        size_t kl = (size_t)(e - p);
        if (kl >= sizeof(key)) kl = sizeof(key) - 1;
        memcpy(key, p, kl);
        key[kl] = '\0';

        p = e + 1;
        while (*p == ' ' || *p == '\t') p++;
        if (*p != '"') {
            snprintf(pending, sizeof(pending), "%s", key);
            continue;
        }
        p++;
        e = strchr(p, '"');
        if (!e) continue;

        if (strcmp(key, "LastPlayed") == 0 && depth > 0 && depth <= 64) {
            const char *parent = stack[depth - 1];
            int numeric = parent[0] != '\0';
            for (const char *q = parent; *q; q++) {
                if (!isdigit((unsigned char)*q)) { numeric = 0; break; }
            }
            if (numeric) steam_time_add(parent, atoll(p));
        }
    }
    fclose(f);
}

static void scan_steam_times() {
    char roots[8][MAX_PATH];
    int count = steam_userdata_roots(roots, 8);

    for (int r = 0; r < count; r++) {
        int duplicate = 0;
        for (int j = 0; j < r; j++) {
            if (strcmp(roots[j], roots[r]) == 0) { duplicate = 1; break; }
        }
        if (duplicate) continue;

        DIR *ud = opendir(roots[r]);
        if (!ud) continue;
        struct dirent *entry;
        while ((entry = readdir(ud))) {
            if (entry->d_name[0] == '.') continue;
            char config_path[MAX_PATH];
            snprintf(config_path, sizeof(config_path), "%s/%s/config/localconfig.vdf",
                     roots[r], entry->d_name);
            steam_parse_localconfig(config_path);
        }
        closedir(ud);
    }
}

static void steam_acf_parse_value(const char *pos, const char *key,
                                  char *out, size_t out_size) {
    char search_key[64];
    snprintf(search_key, sizeof(search_key), "\"%s\"", key);
    const char *kp = strstr(pos, search_key);
    if (!kp) { out[0] = '\0'; return; }
    kp += strlen(search_key);
    while (*kp && *kp != '"') kp++;
    if (*kp++ != '"') { out[0] = '\0'; return; }
    const char *end = strchr(kp, '"');
    if (!end) { out[0] = '\0'; return; }
    size_t len = end - kp;
    if (len >= out_size) len = out_size - 1;
    strncpy(out, kp, len);
    out[len] = '\0';
}

int should_exclude_steam(const char *name) {
    const char *excludes[] = {
        "Proton", "Steam Runtime", "Steamworks", "Steam Client",
        "Steam", "SteamVR", "Steam Linux Runtime", NULL
    };
    for (int i = 0; excludes[i]; i++) {
        if (strcasestr(name, excludes[i])) return 1;
    }
    return 0;
}

void scan_steam() {
    const char *data_home = get_xdg_data_home();

    const char *steam_roots[] = {
        "/Steam",
        "/.steam/steam",
        "/.local/share/Steam",
        "/.var/app/com.valvesoftware.Steam/.local/share/Steam",
        NULL
    };

    char (*steamapps_paths)[MAX_PATH] = calloc(MAX_GAMES, MAX_PATH);
    if (!steamapps_paths) return;
    int num_steamapps = 0;

    for (int r = 0; steam_roots[r]; r++) {
        char sp[MAX_PATH];
        snprintf(sp, sizeof(sp), "%s%s/steamapps", data_home, steam_roots[r]);
        if (file_exists(sp)) {
            strncpy(steamapps_paths[num_steamapps++], sp, MAX_PATH - 1);
        }
    }

    for (int r = 0; steam_roots[r]; r++) {
        char vdf_path[MAX_PATH];
        snprintf(vdf_path, sizeof(vdf_path), "%s%s/steamapps/libraryfolders.vdf",
                 data_home, steam_roots[r]);

        FILE *f = fopen(vdf_path, "r");
        if (!f) continue;

        fseek(f, 0, SEEK_END);
        long len = ftell(f);
        rewind(f);
        char *content = malloc(len + 1);
        if (!content) { fclose(f); continue; }
        fread(content, 1, len, f);
        content[len] = '\0';
        fclose(f);

        char *p = content;
        while ((p = strstr(p, "\"path\""))) {
            p += 6;
            while (*p && *p != '"') p++;
            if (*p++ != '"') continue;
            char *end = strchr(p, '"');
            if (!end) continue;

            char path_buf[MAX_PATH];
            size_t plen = end - p;
            if (plen >= sizeof(path_buf)) plen = sizeof(path_buf) - 1;
            strncpy(path_buf, p, plen);
            path_buf[plen] = '\0';

            char sa[MAX_PATH];
            snprintf(sa, sizeof(sa), "%s/steamapps", path_buf);
            if (file_exists(sa)) {
                int found = 0;
                for (int i = 0; i < num_steamapps; i++) {
                    if (strcmp(steamapps_paths[i], sa) == 0) { found = 1; break; }
                }
                if (!found && num_steamapps < MAX_GAMES) {
                    strncpy(steamapps_paths[num_steamapps++], sa, MAX_PATH - 1);
                }
            }

            p = end;
        }
        free(content);
    }

    if (num_steamapps == 0) { free(steamapps_paths); return; }

    for (int s = 0; s < num_steamapps; s++) {
        DIR *dir = opendir(steamapps_paths[s]);
        if (!dir) continue;

        struct dirent *entry;
        while ((entry = readdir(dir))) {
            if (strncmp(entry->d_name, "appmanifest_", 12) != 0) continue;
            if (strcmp(entry->d_name + strlen(entry->d_name) - 4, ".acf") != 0) continue;

            char acf_path[MAX_PATH];
            snprintf(acf_path, sizeof(acf_path), "%s/%s",
                     steamapps_paths[s], entry->d_name);

            FILE *f = fopen(acf_path, "r");
            if (!f) continue;

            fseek(f, 0, SEEK_END);
            long flen = ftell(f);
            rewind(f);
            char *acf_content = malloc(flen + 1);
            if (!acf_content) { fclose(f); continue; }
            fread(acf_content, 1, flen, f);
            acf_content[flen] = '\0';
            fclose(f);

            char appid_str[32], name[MAX_STR];
            steam_acf_parse_value(acf_content, "appid", appid_str, sizeof(appid_str));
            steam_acf_parse_value(acf_content, "name", name, sizeof(name));

            free(acf_content);

            if (!appid_str[0] || !name[0] || should_exclude_steam(name)) continue;
            if (game_exists(name)) continue;

            char header[MAX_PATH] = "";
            char candidates[MAX_PATH];

            snprintf(candidates, sizeof(candidates), "%s/../appcache/librarycache/%s_header.jpg",
                     steamapps_paths[s], appid_str);
            if (file_exists(candidates)) strncpy(header, candidates, MAX_PATH - 1);

            if (!header[0]) {
                snprintf(candidates, sizeof(candidates),
                         "%s/../appcache/librarycache/%s/library_600x900.jpg",
                         steamapps_paths[s], appid_str);
                if (file_exists(candidates)) strncpy(header, candidates, MAX_PATH - 1);
            }

            if (!header[0]) {
                snprintf(candidates, sizeof(candidates), "%s/gamelauncher/steam/%s.jpg",
                         get_xdg_cache_home(), appid_str);
                if (file_exists(candidates)) strncpy(header, candidates, MAX_PATH - 1);
            }

            char run_command[MAX_RUN_CMD];
            snprintf(run_command, sizeof(run_command), "steam://rungameid/%s", appid_str);

            add_game(appid_str, name, "steam", header, "", run_command, "",
                     steam_time_get(appid_str));
        }
        closedir(dir);
    }
    free(steamapps_paths);
}

typedef struct {
    SqliteTable *t;
    int col_id;
    int col_name;
    int col_slug;
    int col_runner;
    int col_installed;
    int col_lastplayed;
} LutrisCtx;

void trim_quotes(char *s);

static int lutris_row_cb(void *ctxp, long long rowid, const unsigned char *rec, int reclen) {
    LutrisCtx *c = ctxp;
    SqliteRecHeader h;
    if (!sq_parse_header(rec, reclen, &h)) return 0;

    char id[MAX_STR] = "0";
    char name[MAX_STR] = "";
    char slug[MAX_STR] = "";
    char runner[MAX_STR] = "linux";

    if (c->t->id_is_rowid)
        snprintf(id, sizeof(id), "%lld", rowid);
    else if (c->col_id >= 0)
        sq_col_text(&h, rec, reclen, c->col_id, id, sizeof(id));

    int has_name = sq_col_text(&h, rec, reclen, c->col_name, name, sizeof(name));
    int has_slug = sq_col_text(&h, rec, reclen, c->col_slug, slug, sizeof(slug));

    if (!has_name || !has_slug) return 0;
    while (name[0] == ' ' || name[0] == '\t') memmove(name, name + 1, strlen(name));
    trim_quotes(name);
    if (!name[0]) return 0;
    if (game_exists(name)) return 0;

    int has_runner = sq_col_text(&h, rec, reclen, c->col_runner, runner, sizeof(runner));
    if (!has_runner) strncpy(runner, "linux", sizeof(runner) - 1);

    if (c->col_installed >= 0 && sq_col_int(&h, rec, reclen, c->col_installed) == 0) return 0;

    long long last_played = 0;
    if (c->col_lastplayed >= 0)
        last_played = sane_timestamp(sq_col_int(&h, rec, reclen, c->col_lastplayed));

    char cover[MAX_PATH] = "";
    const char *cover_dirs[] = {
        "/.local/share/lutris/coverart",
        "/.var/app/net.lutris.Lutris/data/lutris/coverart",
        "/.cache/lutris/coverart",
        NULL
    };

    for (int cd = 0; cover_dirs[cd]; cd++) {
        char cover_dir[MAX_PATH];
        snprintf(cover_dir, sizeof(cover_dir), "%s%s", get_home(), cover_dirs[cd]);

        const char *exts[] = {".jpg", ".png", ".jpeg", NULL};
        for (int e = 0; exts[e]; e++) {
            char fp[MAX_PATH];
            snprintf(fp, sizeof(fp), "%s/%s%s", cover_dir, slug, exts[e]);
            if (file_exists(fp)) {
                strncpy(cover, fp, MAX_PATH - 1);
                break;
            }
        }
        if (cover[0]) break;
    }

    char run_command[MAX_RUN_CMD];
    snprintf(run_command, sizeof(run_command), "lutris:rungame/%s", slug);

    add_game(id, name, "lutris", cover, "", run_command, slug, last_played);
    return 0;
}

void scan_lutris() {
    char db_paths[8][MAX_PATH];
    int num_dbs = 0;
    const char *data_home = get_xdg_data_home();

    const char *paths[] = {
        "/lutris/pga.db",
        "/lutris/lutris.db",
        "/lutris/db.sqlite",
        NULL
    };

    for (int i = 0; paths[i]; i++) {
        snprintf(db_paths[num_dbs], MAX_PATH, "%s%s", data_home, paths[i]);
        num_dbs++;
    }

    char flatpak_path[MAX_PATH];
    snprintf(flatpak_path, sizeof(flatpak_path),
             "%s/.var/app/net.lutris.Lutris/data/lutris/pga.db", get_home());
    if (file_exists(flatpak_path))
        strncpy(db_paths[num_dbs++], flatpak_path, MAX_PATH - 1);

    snprintf(flatpak_path, sizeof(flatpak_path),
             "%s/.var/app/net.lutris.Lutris/data/lutris/lutris.db", get_home());
    if (file_exists(flatpak_path))
        strncpy(db_paths[num_dbs++], flatpak_path, MAX_PATH - 1);

    snprintf(flatpak_path, sizeof(flatpak_path),
             "%s/.var/app/net.lutris.Lutris/data/lutris/db.sqlite", get_home());
    if (file_exists(flatpak_path))
        strncpy(db_paths[num_dbs++], flatpak_path, MAX_PATH - 1);

    char *chosen_db = NULL;
    time_t newest = 0;

    for (int i = 0; i < num_dbs; i++) {
        if (!file_exists(db_paths[i])) continue;
        struct stat st;
        stat(db_paths[i], &st);
        if (st.st_mtime > newest) {
            newest = st.st_mtime;
            chosen_db = db_paths[i];
        }
    }

    if (!chosen_db) {
        const char *lutris_dirs[] = {
            "/lutris",
            "/.var/app/net.lutris.Lutris/data/lutris",
            NULL
        };

        for (int d = 0; lutris_dirs[d]; d++) {
            char dir_path[MAX_PATH];
            snprintf(dir_path, sizeof(dir_path), "%s%s", data_home, lutris_dirs[d]);

            DIR *dir = opendir(dir_path);
            if (!dir) continue;

            struct dirent *entry;
            while ((entry = readdir(dir))) {
                char *dot = strrchr(entry->d_name, '.');
                if (!dot || strcmp(dot, ".db") != 0) continue;

                char fp[MAX_PATH];
                snprintf(fp, sizeof(fp), "%s/%s", dir_path, entry->d_name);

                struct stat st;
                stat(fp, &st);
                if (st.st_mtime > newest) {
                    newest = st.st_mtime;
                    chosen_db = fp;
                }
            }
            closedir(dir);
        }
    }

    if (!chosen_db) return;

    SqliteDb db;
    if (!sq_open(&db, chosen_db)) return;

    struct {
        const char *name;
        int require_installed;
        int filter_installed;
    } cands[] = {
        {"games", 1, 1},
        {"installed_game", 0, 0},
        {"game", 1, 1},
        {NULL, 0, 0}
    };

    SqliteTable t;

    for (int i = 0; cands[i].name; i++) {
        memset(&t, 0, sizeof(t));
        if (!sq_find_table(&db, cands[i].name, &t)) continue;

        int col_id = sq_column_index(&t, "id");
        int col_name = sq_column_index(&t, "name");
        int col_slug = sq_column_index(&t, "slug");
        int col_runner = sq_column_index(&t, "runner");
        if (col_id < 0 || col_name < 0 || col_slug < 0 || col_runner < 0) continue;

        int col_installed = sq_column_index(&t, "installed");
        if (cands[i].require_installed && col_installed < 0) continue;

        LutrisCtx ctx;
        ctx.t = &t;
        ctx.col_id = col_id;
        ctx.col_name = col_name;
        ctx.col_slug = col_slug;
        ctx.col_runner = col_runner;
        ctx.col_installed = cands[i].filter_installed ? col_installed : -1;
        ctx.col_lastplayed = sq_column_index(&t, "lastplayed");

        sq_walk_table(&db, t.rootpage, lutris_row_cb, &ctx);
        break;
    }

    sq_close(&db);
}

void trim_quotes(char *s) {
    size_t l = strlen(s);
    while (l > 0 && (s[l - 1] == ' ' || s[l - 1] == '\t' ||
                     s[l - 1] == '\n' || s[l - 1] == '\r')) s[--l] = '\0';
    if (l >= 2 && ((s[0] == '"' && s[l - 1] == '"') ||
                   (s[0] == '\'' && s[l - 1] == '\''))) {
        memmove(s, s + 1, l - 2);
        s[l - 2] = '\0';
        l -= 2;
        while (l > 0 && (s[l - 1] == ' ' || s[l - 1] == '\t')) s[--l] = '\0';
    }
}

void scan_lutris_manual_files() {
    const char *data_home = get_xdg_data_home();
    char games_dir[MAX_PATH];
    snprintf(games_dir, sizeof(games_dir), "%s/lutris/games", data_home);

    DIR *dir = opendir(games_dir);
    if (!dir) return;

    struct dirent *entry;
    while ((entry = readdir(dir))) {
        char *dot = strrchr(entry->d_name, '.');
        if (!dot || (strcmp(dot, ".yml") != 0 && strcmp(dot, ".yaml") != 0)) continue;

        char fp[MAX_PATH];
        snprintf(fp, sizeof(fp), "%s/%s", games_dir, entry->d_name);

        FILE *f = fopen(fp, "r");
        if (!f) continue;

        char name[MAX_STR] = "";
        char file_slug[MAX_STR] = "";
        char line[1024];
        while (fgets(line, sizeof(line), f)) {
            const char *k = line;
            while (*k == ' ' || *k == '\t') k++;
            if (strncmp(k, "name:", 5) == 0) {
                const char *v = k + 5;
                while (*v == ' ' || *v == '\t') v++;
                size_t l = strlen(v);
                while (l > 0 && (v[l - 1] == '\n' || v[l - 1] == '\r' ||
                                 v[l - 1] == ' ' || v[l - 1] == '\t')) l--;
                if (l >= MAX_STR) l = MAX_STR - 1;
                strncpy(name, v, l);
                name[l] = '\0';
                trim_quotes(name);
            } else if (strncmp(k, "slug:", 5) == 0) {
                const char *v = k + 5;
                while (*v == ' ' || *v == '\t') v++;
                size_t l = strlen(v);
                while (l > 0 && (v[l - 1] == '\n' || v[l - 1] == '\r' ||
                                 v[l - 1] == ' ' || v[l - 1] == '\t')) l--;
                if (l >= MAX_STR) l = MAX_STR - 1;
                strncpy(file_slug, v, l);
                file_slug[l] = '\0';
                trim_quotes(file_slug);
            }
            if (name[0] && file_slug[0]) break;
        }
        fclose(f);

        if (!name[0]) continue;
        if (game_exists(name)) continue;

        char slug[MAX_STR];
        if (file_slug[0]) {
            strncpy(slug, file_slug, MAX_STR - 1);
            slug[MAX_STR - 1] = '\0';
        } else {
            size_t wi = 0;
            for (size_t si = 0; name[si] && wi + 1 < sizeof(slug); si++) {
                slug[wi++] = isalnum((unsigned char)name[si]) ?
                             tolower((unsigned char)name[si]) : '-';
            }
            slug[wi] = '\0';
        }

        char run_command[MAX_RUN_CMD];
        snprintf(run_command, sizeof(run_command), "lutris:rungame/%s", slug);

        add_game("0", name, "lutris", "", "", run_command, slug, 0);
    }
    closedir(dir);
}

typedef struct {
    char **keys;
    char **values;
    int count;
    int cap;
} KVMap;

void kv_init(KVMap *m) {
    m->keys = NULL;
    m->values = NULL;
    m->count = 0;
    m->cap = 0;
}

void kv_free(KVMap *m) {
    for (int i = 0; i < m->count; i++) {
        free(m->keys[i]);
        free(m->values[i]);
    }
    free(m->keys);
    free(m->values);
    m->keys = NULL;
    m->values = NULL;
    m->count = 0;
    m->cap = 0;
}

void kv_add(KVMap *m, const char *key, const char *value) {
    if (m->count >= m->cap) {
        m->cap = m->cap ? m->cap * 2 : 16;
        m->keys = realloc(m->keys, m->cap * sizeof(char *));
        m->values = realloc(m->values, m->cap * sizeof(char *));
    }
    m->keys[m->count] = strdup(key);
    m->values[m->count] = strdup(value);
    m->count++;
}

char *kv_get(KVMap *m, const char *key) {
    for (int i = 0; i < m->count; i++) {
        if (strcmp(m->keys[i], key) == 0) return m->values[i];
    }
    return NULL;
}

char *json_extract_string(const char *json, const char *key) {
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *p = strstr(json, search);
    if (!p) return NULL;
    p += strlen(search);
    while (*p && *p != '"') p++;
    if (*p != '"') return NULL;
    p++;
    size_t max_len = 65536;
    char *result = malloc(max_len);
    if (!result) return NULL;
    size_t o = 0;
    while (*p && *p != '"' && o < max_len - 1) {
        if (*p == '\\' && *(p + 1)) {
            p++;
            switch (*p) {
                case 'n': result[o++] = '\n'; break;
                case 'r': result[o++] = '\r'; break;
                case 't': result[o++] = '\t'; break;
                case '/': result[o++] = '/'; break;
                default:  result[o++] = *p; break;
            }
        } else {
            result[o++] = *p;
        }
        p++;
    }
    result[o] = '\0';
    return result;
}

int json_extract_bool(const char *json, const char *key) {
    char search[128];
    snprintf(search, sizeof(search), "\"%s\"", key);
    const char *p = strstr(json, search);
    if (!p) return 0;
    p += strlen(search);
    while (*p && *p != 't' && *p != 'f') p++;
    return (strncmp(p, "true", 4) == 0);
}

static long long parse_iso8601_utc(const char *s) {
    int y = 0, mo = 0, d = 0, h = 0, mi = 0, se = 0;
    if (!s || sscanf(s, "%d-%d-%dT%d:%d:%d", &y, &mo, &d, &h, &mi, &se) != 6) return 0;
    struct tm tmv;
    memset(&tmv, 0, sizeof(tmv));
    tmv.tm_year = y - 1900;
    tmv.tm_mon = mo - 1;
    tmv.tm_mday = d;
    tmv.tm_hour = h;
    tmv.tm_min = mi;
    tmv.tm_sec = se;
    return sane_timestamp((long long)timegm(&tmv));
}

/* Heroic keeps per-app play history in store/timestamp.json:
 * { "<app_id>": { "firstPlayed": "...", "lastPlayed": "<ISO>", "totalPlayed": n } } */
static void heroic_load_play_times(const char *config_home, KVMap *times) {
    char path[MAX_PATH];
    snprintf(path, sizeof(path), "%s/heroic/store/timestamp.json", config_home);
    if (!file_exists(path)) return;
    FILE *f = fopen(path, "r");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    rewind(f);
    if (len <= 0) { fclose(f); return; }
    char *content = malloc((size_t)len + 1);
    if (!content) { fclose(f); return; }
    size_t n = fread(content, 1, (size_t)len, f);
    content[n] = '\0';
    fclose(f);

    const char *p = content;
    while ((p = strstr(p, "\"lastPlayed\""))) {
        const char *brace = p;
        while (brace > content && *brace != '{') brace--;
        if (*brace != '{') { p++; continue; }

        const char *q = brace - 1;
        while (q > content && *q != '"') q--;
        if (*q != '"') { p++; continue; }
        const char *key_end = q;
        q--;
        while (q > content && *q != '"') q--;
        if (*q != '"') { p++; continue; }

        char key[128];
        size_t kl = (size_t)(key_end - (q + 1));
        if (kl >= sizeof(key)) kl = sizeof(key) - 1;
        memcpy(key, q + 1, kl);
        key[kl] = '\0';

        const char *v = p + 12;
        while (*v && *v != ':') v++;
        if (*v != ':') { p++; continue; }
        v++;
        while (*v == ' ' || *v == '\t') v++;
        if (*v != '"') { p++; continue; }
        v++;
        const char *ve = strchr(v, '"');
        if (!ve) break;

        char iso[64];
        size_t il = (size_t)(ve - v);
        if (il >= sizeof(iso)) il = sizeof(iso) - 1;
        memcpy(iso, v, il);
        iso[il] = '\0';

        long long ts = parse_iso8601_utc(iso);
        if (ts > 0) {
            char buf[32];
            snprintf(buf, sizeof(buf), "%lld", ts);
            kv_add(times, key, buf);
        }
        p = ve;
    }
    free(content);
}

void heroic_scan_sideloaded(const char *config_home, KVMap *times) {
    char path[MAX_PATH];
    snprintf(path, sizeof(path), "%s/heroic/sideload_apps/library.json", config_home);
    if (!file_exists(path)) return;
    FILE *f = fopen(path, "r");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    rewind(f);
    char *content = malloc(len + 1);
    if (!content) { fclose(f); return; }
    fread(content, 1, len, f);
    content[len] = '\0';
    fclose(f);
    char *p = content;
    int brace_depth = 0;
    while (*p) {
        p = strstr(p, "\"games\"");
        if (!p) break;
        p += 7;
        while (*p && *p != '[') p++;
        if (*p != '[') continue;
        p++;
        brace_depth = 0;
        char *obj_start = NULL;
        while (*p) {
            if (*p == '{') {
                if (brace_depth == 0) obj_start = p;
                brace_depth++;
            } else if (*p == '}') {
                brace_depth--;
                if (brace_depth == 0 && obj_start) {
                    size_t obj_len = p - obj_start + 1;
                    char *obj = malloc(obj_len + 1);
                    strncpy(obj, obj_start, obj_len);
                    obj[obj_len] = '\0';
                    char *app_name = json_extract_string(obj, "app_name");
                    char *title = json_extract_string(obj, "title");
                    int installed = json_extract_bool(obj, "is_installed");
                    char *art_square = json_extract_string(obj, "art_square");
                    char *art_cover = json_extract_string(obj, "art_cover");
                    char *art = (art_square && art_square[0]) ? art_square : art_cover;
                    if (title && installed && !game_exists(title)) {
                        char cover_path[MAX_PATH] = "";
                        char cover_url[MAX_PATH] = "";
                        if (art && strstr(art, "http")) {
                            strncpy(cover_url, art, MAX_PATH - 1);
                        } else if (art) {
                            strncpy(cover_path, art, MAX_PATH - 1);
                        }
                        char run_command[MAX_RUN_CMD];
                        snprintf(run_command, sizeof(run_command),
                                 "heroic://launch/sideload/%s", app_name ? app_name : "");
                        char *lp = app_name ? kv_get(times, app_name) : NULL;
                        add_game(app_name ? app_name : "", title, "heroic",
                                 cover_path, cover_url, run_command, "",
                                 lp ? atoll(lp) : 0);
                    }
                    free(app_name); free(title); free(art_square); free(art_cover); free(obj);
                    obj_start = NULL;
                }
            }
            if (*p) p++;
        }
    }
    free(content);
}

void heroic_load_installed_ids(const char *config_home, char installed_ids[][64], int *count) {
    const char *install_files[] = {
        "/heroic/store_cache/legendary_install_info.json",
        "/heroic/store_cache/gog_install_info.json",
        "/heroic/store_cache/nile_install_info.json",
        NULL
    };
    *count = 0;
    for (int f = 0; install_files[f]; f++) {
        char path[MAX_PATH];
        snprintf(path, sizeof(path), "%s%s", config_home, install_files[f]);
        if (!file_exists(path)) continue;
        FILE *fp = fopen(path, "r");
        if (!fp) continue;
        fseek(fp, 0, SEEK_END);
        long len = ftell(fp);
        rewind(fp);
        char *content = malloc(len + 1);
        if (!content) { fclose(fp); continue; }
        fread(content, 1, len, fp);
        content[len] = '\0';
        fclose(fp);
        char *p = content;
        while (*p) {
            while (*p && *p != '"') p++;
            if (!*p) break;
            p++;
            char *end = strchr(p, '"');
            if (!end) break;
            size_t id_len = end - p;
            if (id_len > 0 && id_len < 64 && strcmp(p, "__timestamp") != 0) {
                if (*count < MAX_GAMES) {
                    strncpy(installed_ids[*count], p, id_len);
                    installed_ids[*count][id_len] = '\0';
                    (*count)++;
                }
            }
            p = end + 1;
        }
        free(content);
    }
}

void heroic_load_library_map(const char *path, KVMap *titles, KVMap *covers) {
    if (!file_exists(path)) return;
    FILE *f = fopen(path, "r");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long len = ftell(f);
    rewind(f);
    char *content = malloc(len + 1);
    if (!content) { fclose(f); return; }
    fread(content, 1, len, f);
    content[len] = '\0';
    fclose(f);
    char *p = content;
    int brace_depth = 0;
    while (*p) {
        p = strstr(p, "\"library\"");
        if (!p) {
            p = content;
            brace_depth = 0;
            char *obj_start = NULL;
            while (*p) {
                if (*p == '{') {
                    if (brace_depth == 0) obj_start = p;
                    brace_depth++;
                } else if (*p == '}') {
                    brace_depth--;
                    if (brace_depth == 0 && obj_start) {
                        size_t olen = p - obj_start + 1;
                        char *obj = malloc(olen + 1);
                        strncpy(obj, obj_start, olen);
                        obj[olen] = '\0';
                        char *app_name = json_extract_string(obj, "app_name");
                        char *title = json_extract_string(obj, "title");
                        char *art_square = json_extract_string(obj, "art_square");
                        char *art_cover = json_extract_string(obj, "art_cover");
                        char *art = (art_square && art_square[0]) ? art_square : art_cover;
                        if (app_name && title) kv_add(titles, app_name, title);
                        if (app_name && art && art[0]) kv_add(covers, app_name, art);
                        free(app_name); free(title); free(art_square); free(art_cover); free(obj);
                        obj_start = NULL;
                    }
                }
                if (*p) p++;
            }
            break;
        }
        p += 8;
        while (*p && *p != '[') p++;
        if (*p++ != '[') break;
        brace_depth = 0;
        char *obj_start = NULL;
        while (*p) {
            if (*p == '{') {
                if (brace_depth == 0) obj_start = p;
                brace_depth++;
            } else if (*p == '}') {
                brace_depth--;
                if (brace_depth == 0 && obj_start) {
                    size_t olen = p - obj_start + 1;
                    char *obj = malloc(olen + 1);
                    strncpy(obj, obj_start, olen);
                    obj[olen] = '\0';
                    char *app_name = json_extract_string(obj, "app_name");
                    char *title = json_extract_string(obj, "title");
                    char *art_square = json_extract_string(obj, "art_square");
                    char *art_cover = json_extract_string(obj, "art_cover");
                    char *art = (art_square && art_square[0]) ? art_square : art_cover;
                    if (app_name && title) kv_add(titles, app_name, title);
                    if (app_name && art && art[0]) kv_add(covers, app_name, art);
                    free(app_name); free(title); free(art_square); free(art_cover); free(obj);
                    obj_start = NULL;
                }
            }
            if (*p) p++;
        }
        break;
    }
    free(content);
}

void heroic_purge_stale_covers() {
    char dir[MAX_PATH];
    snprintf(dir, sizeof(dir), "%s/gamelauncher/heroic", get_xdg_cache_home());
    char tag[MAX_PATH];
    snprintf(tag, sizeof(tag), "%s/.artv", dir);
    FILE *f = fopen(tag, "r");
    if (f) {
        char v[16] = "";
        if (fgets(v, sizeof(v), f) && v[0] == '2') { fclose(f); return; }
        fclose(f);
    }
    DIR *d = opendir(dir);
    if (d) {
        struct dirent *e;
        while ((e = readdir(d))) {
            if (e->d_name[0] == '.') continue;
            char fp[MAX_PATH];
            snprintf(fp, sizeof(fp), "%s/%s", dir, e->d_name);
            unlink(fp);
        }
        closedir(d);
    }
    mkdir(dir, 0755);
    f = fopen(tag, "w");
    if (f) { fputs("2\n", f); fclose(f); }
}

void scan_heroic() {
    const char *config_home = get_xdg_config_home();
    heroic_purge_stale_covers();
    KVMap times;
    kv_init(&times);
    heroic_load_play_times(config_home, &times);
    heroic_scan_sideloaded(config_home, &times);
    char installed_ids[MAX_GAMES][64];
    int num_installed = 0;
    heroic_load_installed_ids(config_home, installed_ids, &num_installed);
    if (num_installed == 0) { kv_free(&times); return; }
    KVMap titles, covers;
    kv_init(&titles);
    kv_init(&covers);
    const char *lib_files[] = { "legendary_library.json", "gog_library.json", "nile_library.json", NULL };
    for (int i = 0; lib_files[i]; i++) {
        char path[MAX_PATH];
        snprintf(path, sizeof(path), "%s/heroic/store_cache/%s", config_home, lib_files[i]);
        heroic_load_library_map(path, &titles, &covers);
    }
    char games_config[MAX_PATH];
    snprintf(games_config, sizeof(games_config), "%s/heroic/GamesConfig", config_home);
    DIR *dir = opendir(games_config);
    if (!dir) { kv_free(&titles); kv_free(&covers); kv_free(&times); return; }
    struct dirent *entry;
    while ((entry = readdir(dir))) {
        char *dot = strrchr(entry->d_name, '.');
        if (!dot || strcmp(dot, ".json") != 0) continue;
        char app_id[64];
        size_t nlen = dot - entry->d_name;
        if (nlen >= sizeof(app_id)) nlen = sizeof(app_id) - 1;
        strncpy(app_id, entry->d_name, nlen);
        app_id[nlen] = '\0';
        int found_installed = 0;
        for (int i = 0; i < num_installed; i++) {
            if (strcmp(installed_ids[i], app_id) == 0) { found_installed = 1; break; }
        }
        if (!found_installed) continue;
        char *title = kv_get(&titles, app_id);
        if (!title) {
            char cfg_path[MAX_PATH];
            snprintf(cfg_path, sizeof(cfg_path), "%s/%s", games_config, entry->d_name);
            FILE *cf = fopen(cfg_path, "r");
            if (cf) {
                fseek(cf, 0, SEEK_END);
                long clen = ftell(cf);
                rewind(cf);
                char *cc = malloc(clen + 1);
                if (cc) {
                    fread(cc, 1, clen, cf);
                    cc[clen] = '\0';
                    char *t = json_extract_string(cc, "name");
                    if (!t) t = json_extract_string(cc, "title");
                    if (t) title = t;
                    free(cc);
                }
                fclose(cf);
            }
        }
        if (!title) continue;
        if (game_exists(title)) continue;
        char cover[MAX_PATH] = "";
        char cover_url[MAX_PATH] = "";
        char icon_path[MAX_PATH];
        snprintf(icon_path, sizeof(icon_path), "%s/heroic/icons/%s.jpg", config_home, app_id);
        if (file_exists(icon_path)) strncpy(cover, icon_path, MAX_PATH - 1);
        else {
            char cache_path[MAX_PATH];
            snprintf(cache_path, sizeof(cache_path), "%s/gamelauncher/heroic", get_xdg_cache_home());
            DIR *cache_dir = opendir(cache_path);
            if (cache_dir) {
                struct dirent *ce;
                while ((ce = readdir(cache_dir))) {
                    if (strstr(ce->d_name, app_id)) {
                        snprintf(cover, sizeof(cover), "%s/%s", cache_path, ce->d_name);
                        break;
                    }
                }
                closedir(cache_dir);
            }
        }
        if (!cover[0]) {
            char *art = kv_get(&covers, app_id);
            if (art) {
                if (strstr(art, "http")) {
                    strncpy(cover_url, art, MAX_PATH - 1);
                } else {
                    strncpy(cover, art, MAX_PATH - 1);
                }
            }
        }
        char run_command[MAX_RUN_CMD];
        snprintf(run_command, sizeof(run_command), "heroic://launch/%s", app_id);
        char *lp = kv_get(&times, app_id);
        add_game(app_id, title, "heroic", cover, cover_url, run_command, "",
                 lp ? atoll(lp) : 0);
    }
    closedir(dir);
    kv_free(&titles); kv_free(&covers); kv_free(&times);
}

int cache_valid(int flags) {
    char ts_path[MAX_PATH];
    snprintf(ts_path, sizeof(ts_path), "%s/gamelauncher/cache_ts", get_xdg_cache_home());
    FILE *f = fopen(ts_path, "r");
    if (!f) return 0;
    long cached_ts;
    if (fscanf(f, "%ld", &cached_ts) != 1) { fclose(f); return 0; }
    fclose(f);

    char games_path[MAX_PATH];
    snprintf(games_path, sizeof(games_path), "%s/gamelauncher/games.json", get_xdg_cache_home());
    struct stat gs;
    if (stat(games_path, &gs) != 0) return 0;

    char ver_path[MAX_PATH];
    snprintf(ver_path, sizeof(ver_path), "%s/gamelauncher/cache_version", get_xdg_cache_home());
    FILE *vf = fopen(ver_path, "r");
    if (!vf) return 0;
    int cached_version = 0;
    if (fscanf(vf, "%d", &cached_version) != 1 || cached_version != CACHE_VERSION) {
        fclose(vf);
        return 0;
    }
    fclose(vf);

    /* Runner selection changes what a scan produces, so the cache only
       applies to the same set of enabled sources. */
    char flags_path[MAX_PATH];
    snprintf(flags_path, sizeof(flags_path), "%s/gamelauncher/cache_flags", get_xdg_cache_home());
    FILE *ff = fopen(flags_path, "r");
    if (!ff) return 0;
    int cached_flags = -1;
    if (fscanf(ff, "%d", &cached_flags) != 1) { fclose(ff); return 0; }
    fclose(ff);
    if (cached_flags != flags) return 0;

    struct stat st;
    const char *data_home = get_xdg_data_home();
    const char *config_home = get_xdg_config_home();

    const char *steam_roots[] = {
        "/Steam", "/.steam/steam",
        "/.local/share/Steam",
        "/.var/app/com.valvesoftware.Steam/.local/share/Steam", NULL
    };
    for (int r = 0; steam_roots[r]; r++) {
        char sp[MAX_PATH];
        snprintf(sp, sizeof(sp), "%s%s/steamapps", data_home, steam_roots[r]);
        if (stat(sp, &st) == 0 && st.st_mtime > cached_ts) return 0;
        char vdf_path[MAX_PATH];
        snprintf(vdf_path, sizeof(vdf_path), "%s%s/steamapps/libraryfolders.vdf", data_home, steam_roots[r]);
        if (stat(vdf_path, &st) == 0 && st.st_mtime > cached_ts) return 0;
    }

    const char *lutris_dbs[] = {
        "/lutris/pga.db", "/lutris/lutris.db", "/lutris/db.sqlite", NULL
    };
    for (int i = 0; lutris_dbs[i]; i++) {
        char lp[MAX_PATH];
        snprintf(lp, sizeof(lp), "%s%s", data_home, lutris_dbs[i]);
        if (stat(lp, &st) == 0 && st.st_mtime > cached_ts) return 0;
    }

    char hp[MAX_PATH];
    snprintf(hp, sizeof(hp), "%s/heroic/GamesConfig", config_home);
    if (stat(hp, &st) == 0 && st.st_mtime > cached_ts) return 0;
    snprintf(hp, sizeof(hp), "%s/heroic/sideload_apps/library.json", config_home);
    if (stat(hp, &st) == 0 && st.st_mtime > cached_ts) return 0;
    snprintf(hp, sizeof(hp), "%s/heroic/store/timestamp.json", config_home);
    if (stat(hp, &st) == 0 && st.st_mtime > cached_ts) return 0;

    /* Last-played timestamps live in the Steam user config files. */
    char roots[8][MAX_PATH];
    int num_roots = steam_userdata_roots(roots, 8);
    for (int r = 0; r < num_roots; r++) {
        DIR *d = opendir(roots[r]);
        if (!d) continue;
        struct dirent *e;
        while ((e = readdir(d))) {
            if (e->d_name[0] == '.') continue;
            char cfg[MAX_PATH];
            snprintf(cfg, sizeof(cfg), "%s/%s/config/localconfig.vdf", roots[r], e->d_name);
            if (stat(cfg, &st) == 0 && st.st_mtime > cached_ts) { closedir(d); return 0; }
        }
        closedir(d);
    }

    for (int r = 0; steam_roots[r]; r++) {
        char vdf_path[MAX_PATH];
        snprintf(vdf_path, sizeof(vdf_path), "%s%s/steamapps/libraryfolders.vdf", data_home, steam_roots[r]);
        FILE *f = fopen(vdf_path, "r");
        if (!f) continue;
        fseek(f, 0, SEEK_END);
        long len = ftell(f);
        rewind(f);
        char *content = malloc(len + 1);
        if (!content) { fclose(f); continue; }
        fread(content, 1, len, f);
        content[len] = '\0';
        fclose(f);
        char *p = content;
        while ((p = strstr(p, "\"path\""))) {
            p += 6;
            while (*p && *p != '"') p++;
            if (*p++ != '"') continue;
            char *end = strchr(p, '"');
            if (!end) continue;
            char path_buf[MAX_PATH];
            size_t plen = end - p;
            if (plen >= sizeof(path_buf)) plen = sizeof(path_buf) - 1;
            strncpy(path_buf, p, plen);
            path_buf[plen] = '\0';
            char sa[MAX_PATH];
            snprintf(sa, sizeof(sa), "%s/steamapps", path_buf);
            if (stat(sa, &st) == 0 && st.st_mtime > cached_ts) { free(content); return 0; }
            p = end;
        }
        free(content);
    }

    return 1;
}

int load_cached_games() {
    char path[MAX_PATH];
    snprintf(path, sizeof(path), "%s/gamelauncher/games.json", get_xdg_cache_home());
    FILE *f = fopen(path, "r");
    if (!f) return 0;
    char buf[65536];
    size_t n;
    int wrote = 0;
    while ((n = fread(buf, 1, sizeof(buf), f)) > 0) {
        if (fwrite(buf, 1, n, stdout) != n) break;
        wrote = 1;
    }
    fclose(f);
    return wrote;
}

void write_cache(int flags) {
    char dir[MAX_PATH];
    snprintf(dir, sizeof(dir), "%s/gamelauncher", get_xdg_cache_home());
    mkdir(dir, 0755);
    char steam_dir[MAX_PATH];
    snprintf(steam_dir, sizeof(steam_dir), "%s/steam", dir);
    mkdir(steam_dir, 0755);
    char heroic_dir[MAX_PATH];
    snprintf(heroic_dir, sizeof(heroic_dir), "%s/heroic", dir);
    mkdir(heroic_dir, 0755);

    char ts_path[MAX_PATH];
    snprintf(ts_path, sizeof(ts_path), "%s/cache_ts", dir);
    FILE *f = fopen(ts_path, "w");
    if (f) { fprintf(f, "%ld\n", (long)time(NULL)); fclose(f); }

    char ver_path[MAX_PATH];
    snprintf(ver_path, sizeof(ver_path), "%s/cache_version", dir);
    f = fopen(ver_path, "w");
    if (f) { fprintf(f, "%d\n", CACHE_VERSION); fclose(f); }

    char flags_path[MAX_PATH];
    snprintf(flags_path, sizeof(flags_path), "%s/cache_flags", dir);
    f = fopen(flags_path, "w");
    if (f) { fprintf(f, "%d\n", flags); fclose(f); }

    char games_path[MAX_PATH];
    snprintf(games_path, sizeof(games_path), "%s/games.json", dir);
    f = fopen(games_path, "w");
    if (!f) return;
    fprintf(f, "[\n");
    for (int i = 0; i < ga.count; i++) {
        Game *g = &ga.games[i];
        fprintf(f, "  {\n");
        fprintf(f, "    \"id\": \"");
        for (const char *s = g->id; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"name\": \"");
        for (const char *s = g->name; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"runner\": \"");
        for (const char *s = g->runner; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"cover\": \"");
        for (const char *s = g->cover; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"cover_url\": \"");
        for (const char *s = g->cover_url; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"run_command\": \"");
        for (const char *s = g->run_command; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"slug\": \"");
        for (const char *s = g->slug; *s; s++) {
            if (*s == '"' || *s == '\\') putc('\\', f);
            putc(*s, f);
        }
        fprintf(f, "\",\n");
        fprintf(f, "    \"last_played\": %lld\n", g->last_played);
        fprintf(f, "  }%s\n", i < ga.count - 1 ? "," : "");
    }
    fprintf(f, "]\n");
    fclose(f);
}

int compare_names(const void *a, const void *b) {
    return strcasecmp(((const Game *)a)->name, ((const Game *)b)->name);
}

int main(int argc, char *argv[]) {
    int use_steam = 0, use_heroic = 0, use_lutris = 0, force = 0;
    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--steam") == 0) use_steam = 1;
        if (strcmp(argv[i], "--heroic") == 0) use_heroic = 1;
        if (strcmp(argv[i], "--lutris") == 0) use_lutris = 1;
        if (strcmp(argv[i], "--no-lutris") == 0) use_lutris = 0;
        if (strcmp(argv[i], "--force") == 0) force = 1;
    }

    int flags = (use_steam ? 1 : 0) | (use_heroic ? 2 : 0) | (use_lutris ? 4 : 0);
    if (!force && cache_valid(flags)) {
        if (load_cached_games()) return 0;
    }

    init_games();
    if (use_lutris) { scan_lutris(); scan_lutris_manual_files(); }
    if (use_steam) { scan_steam_times(); scan_steam(); }
    if (use_heroic) { scan_heroic(); }
    qsort(ga.games, ga.count, sizeof(Game), compare_names);
    print_json();
    write_cache(flags);
    free_games();
    return 0;
}
