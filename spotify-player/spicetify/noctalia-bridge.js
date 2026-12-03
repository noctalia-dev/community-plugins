// Noctalia Spotify Player — Spicetify Local Bridge Extension
// Connects directly from the running Spotify desktop client to the local
// Noctalia Spotify daemon over ws://127.0.0.1:19731/ws (no Spotify Web API
// or Developer Dashboard Client ID required!).
(function noctaliaSpotifyBridge() {
  "use strict";

  const PORT = Number(window.localStorage.getItem("noctalia_bridge_port") || 19731);
  const WS_URL = `ws://127.0.0.1:${PORT}/ws`;
  const RECONNECT_MS = 2500;

  if (!window.Spicetify || !Spicetify.Platform || !Spicetify.Player) {
    setTimeout(noctaliaSpotifyBridge, 300);
    return;
  }

  let ws = null;
  let reconnectTimer = null;

  function pickImage(images) {
    if (!Array.isArray(images) || images.length === 0) return "";
    const first = images[0];
    const url = typeof first === "string" ? first : first?.url || "";
    if (url.startsWith("spotify:image:")) {
      return "https://i.scdn.co/image/" + url.slice("spotify:image:".length);
    }
    return url;
  }

  function normTrack(raw) {
    if (!raw || typeof raw !== "object") return null;
    const item = raw.item || raw.track || raw;
    const uri = item.uri || "";
    if (!uri) return null;
    const artistsArr = item.artists || item.artist || [];
    const artists = Array.isArray(artistsArr)
      ? artistsArr.map((a) => (typeof a === "string" ? a : a?.name || "")).filter(Boolean).join(", ")
      : String(item.metadata?.artist_name || "");
    const albumName =
      (typeof item.album === "object" ? item.album?.name : item.album) ||
      item.metadata?.album_title ||
      "";
    const coverUrl =
      pickImage(item.album?.images) ||
      pickImage(item.images) ||
      (item.metadata?.image_url ? pickImage([item.metadata.image_url]) : "");
    const durationMs = Number(
      item.duration?.milliseconds ?? item.duration_ms ?? item.metadata?.duration ?? 0
    );
    return {
      id: item.uid || uri.split(":").pop() || "",
      uri,
      name: item.name || item.metadata?.title || "",
      artists,
      album: albumName,
      durationMs: Number.isFinite(durationMs) ? durationMs : 0,
      coverUrl,
      explicit: Boolean(item.isExplicit || item.explicit),
    };
  }

  function flattenPlaylists(node, out) {
    if (!node) return;
    const items = Array.isArray(node) ? node : node.items || [];
    for (const item of items) {
      if (!item) continue;
      if (item.type === "folder" && Array.isArray(item.items)) {
        flattenPlaylists(item.items, out);
        continue;
      }
      if (item.type === "playlist" || (typeof item.uri === "string" && item.uri.includes(":playlist:"))) {
        out.push({
          id: (item.uri || "").split(":").pop() || "",
          uri: item.uri || "",
          name: item.name || "Untitled",
          owner: item.owner?.name || item.owner?.username || "",
          total: Number(item.totalLength ?? item.length ?? 0),
          coverUrl: pickImage(item.images),
        });
      }
    }
  }

  async function handlePlaylists() {
    const rootlist = Spicetify.Platform.RootlistAPI;
    if (!rootlist || typeof rootlist.getContents !== "function") {
      throw new Error("Spicetify RootlistAPI unavailable");
    }
    const contents = await rootlist.getContents();
    const playlists = [];
    flattenPlaylists(contents, playlists);
    return { playlists };
  }

  async function handlePlaylistTracks(params) {
    const id = String(params?.id || "");
    const limit = Number(params?.limit || 50);
    const offset = Number(params?.offset || 0);
    const uri = id.startsWith("spotify:") ? id : `spotify:playlist:${id}`;
    const api = Spicetify.Platform.PlaylistAPI;
    if (!api || typeof api.getContents !== "function") {
      throw new Error("Spicetify PlaylistAPI unavailable");
    }
    const data = await api.getContents(uri, { offset, limit });
    const rawItems = data?.items || [];
    const tracks = rawItems.map(normTrack).filter(Boolean);
    const total = Number(data?.totalLength ?? tracks.length);
    return { tracks, total, offset, hasMore: offset + tracks.length < total };
  }

  async function handleLiked(params) {
    const limit = Number(params?.limit || 50);
    const offset = Number(params?.offset || 0);
    const api = Spicetify.Platform.LibraryAPI;
    if (!api || typeof api.getTracks !== "function") {
      throw new Error("Spicetify LibraryAPI unavailable");
    }
    const data = await api.getTracks({ offset, limit });
    const rawItems = data?.items || [];
    const tracks = rawItems.map(normTrack).filter(Boolean);
    const total = Number(data?.totalLength ?? tracks.length);
    return { tracks, total, offset, hasMore: offset + tracks.length < total };
  }

  async function handleSearch(params) {
    const query = String(params?.query || "").trim();
    const limit = Number(params?.limit || 20);
    if (!query) return { tracks: [] };

    // Try Spicetify GraphQL / Pathfinder search first, fall back to CosmosAsync web search
    if (Spicetify.GraphQL && Spicetify.GraphQL.Definitions?.searchTracks) {
      const resp = await Spicetify.GraphQL.Request(Spicetify.GraphQL.Definitions.searchTracks, {
        searchTerm: query,
        offset: 0,
        limit,
        numberOfTopResults: 5,
        includeAudiobooks: false,
      });
      const edges = resp?.data?.searchV2?.tracksV2?.items || [];
      const tracks = edges
        .map((e) => {
          const d = e?.item?.data;
          if (!d || !d.uri) return null;
          const artists = (d.artists?.items || []).map((a) => a?.profile?.name).filter(Boolean).join(", ");
          const cover = pickImage(d.albumOfTrack?.coverArt?.sources || []);
          return {
            id: d.id || d.uri.split(":").pop(),
            uri: d.uri,
            name: d.name || "",
            artists,
            album: d.albumOfTrack?.name || "",
            durationMs: Number(d.duration?.totalMilliseconds || 0),
            coverUrl: cover,
            explicit: d.contentRating?.label === "EXPLICIT",
          };
        })
        .filter(Boolean);
      return { tracks };
    }

    const res = await Spicetify.CosmosAsync.get(
      `https://api.spotify.com/v1/search?q=${encodeURIComponent(query)}&type=track&limit=${Math.min(limit, 25)}`
    );
    const items = res?.tracks?.items || [];
    return { tracks: items.map(normTrack).filter(Boolean) };
  }

  async function handleQueue() {
    const q = Spicetify.Queue || (await Spicetify.Platform.PlayerAPI?.getQueue?.());
    const current = normTrack(q?.track || Spicetify.Player.data?.item);
    const nextTracks = (q?.nextTracks || q?.nextUp || [])
      .map((entry) => normTrack(entry?.contextTrack || entry))
      .filter(Boolean)
      .slice(0, 50);
    return { current, queue: nextTracks };
  }

  async function handleQueueAdd(params) {
    const uri = String(params?.uri || "");
    if (!uri) throw new Error("Missing track URI");
    if (typeof Spicetify.addToQueue === "function") {
      await Spicetify.addToQueue([{ uri }]);
    } else if (Spicetify.Platform.PlayerAPI?.addToQueue) {
      await Spicetify.Platform.PlayerAPI.addToQueue([{ uri }]);
    } else {
      throw new Error("addToQueue API unavailable");
    }
    return { ok: true };
  }

  async function handleLikedContains(params) {
    const uris = Array.isArray(params?.uris) ? params.uris.filter(Boolean) : [];
    const api = Spicetify.Platform.LibraryAPI;
    if (!uris.length || !api || typeof api.contains !== "function") {
      return { liked: {} };
    }
    const flags = await api.contains(...uris);
    const liked = {};
    uris.forEach((u, i) => {
      liked[u] = Boolean(Array.isArray(flags) ? flags[i] : false);
    });
    return { liked };
  }

  async function handleLikedSet(params, saved) {
    const uri = String(params?.uri || "");
    if (!uri) throw new Error("Missing track URI");
    const api = Spicetify.Platform.LibraryAPI;
    if (!api) throw new Error("Spicetify LibraryAPI unavailable");
    if (saved) {
      await api.add({ uris: [uri] });
    } else {
      await api.remove({ uris: [uri] });
    }
    return { ok: true, uri, saved: Boolean(saved) };
  }

  async function handleQueueRemove(params) {
    const uri = String(params?.uri || "");
    if (!uri) throw new Error("Missing track URI");
    if (typeof Spicetify.removeFromQueue === "function") {
      await Spicetify.removeFromQueue([{ uri }]);
    } else if (Spicetify.Platform.PlayerAPI?.removeFromQueue) {
      await Spicetify.Platform.PlayerAPI.removeFromQueue([{ uri }]);
    } else {
      throw new Error("removeFromQueue API unavailable");
    }
    return { ok: true };
  }

  async function handlePlay(params) {
    const uri = String(params?.uri || "");
    const contextUri = String(params?.contextUri || "");
    const playerApi = Spicetify.Platform.PlayerAPI;
    if (contextUri && uri && playerApi?.play) {
      await playerApi.play({ uri: contextUri }, {}, { skipTo: { uri } });
      return { ok: true };
    }
    if (uri) {
      await Spicetify.Player.playUri(uri);
      return { ok: true };
    }
    if (contextUri) {
      await Spicetify.Player.playUri(contextUri);
      return { ok: true };
    }
    Spicetify.Player.play();
    return { ok: true };
  }

  async function handleLyrics(params) {
    const trackId = String(params?.trackId || "").replace(/^spotify:track:/, "");
    if (!trackId) return { synced: false, lines: [] };
    try {
      const data = await Spicetify.CosmosAsync.get(
        `https://spclient.wg.spotify.com/color-lyrics/v2/track/${encodeURIComponent(trackId)}?format=json&market=from_token`
      );
      const rawLines = data?.lyrics?.lines || [];
      if (!rawLines.length) return { synced: false, lines: [] };
      const synced = data?.lyrics?.syncType === "LINE_SYNCED";
      return {
        synced,
        lines: rawLines.map((l) => ({
          timeMs: synced ? Number(l.startTimeMs || 0) : -1,
          text: String(l.words || ""),
        })),
      };
    } catch {
      return { synced: false, lines: [] };
    }
  }

  async function dispatch(method, params) {
    switch (method) {
      case "playlists":
        return handlePlaylists();
      case "playlist_tracks":
        return handlePlaylistTracks(params);
      case "liked":
        return handleLiked(params);
      case "liked_contains":
        return handleLikedContains(params);
      case "liked_add":
        return handleLikedSet(params, true);
      case "liked_remove":
        return handleLikedSet(params, false);
      case "search":
        return handleSearch(params);
      case "queue":
        return handleQueue();
      case "queue_add":
        return handleQueueAdd(params);
      case "queue_remove":
        return handleQueueRemove(params);
      case "play":
        return handlePlay(params);
      case "lyrics":
        return handleLyrics(params);
      case "seek":
        Spicetify.Player.seek(Number(params?.positionMs || 0));
        return { ok: true };
      case "volume":
        Spicetify.Player.setVolume(Math.max(0, Math.min(1, Number(params?.volume ?? 1))));
        return { ok: true };
      case "shuffle": {
        const mode = String(params?.mode || (params?.enabled ? "on" : "off")).toLowerCase();
        const enabled = mode === "on" || mode === "smart";
        Spicetify.Player.setShuffle(enabled);
        try {
          if (Spicetify.Platform?.PlayerAPI?.setOptions) {
            await Spicetify.Platform.PlayerAPI.setOptions({
              modes: { context_enhancement: mode === "smart" ? "RECOMMENDATION" : "NONE" },
            });
          }
        } catch {}
        return { ok: true, mode };
      }
      case "repeat": {
        const map = { None: 0, Playlist: 1, Track: 2 };
        Spicetify.Player.setRepeat(map[params?.mode] ?? 0);
        return { ok: true };
      }
      default:
        throw new Error(`Unknown bridge method: ${method}`);
    }
  }

  function scheduleReconnect() {
    if (reconnectTimer) return;
    reconnectTimer = setTimeout(() => {
      reconnectTimer = null;
      connect();
    }, RECONNECT_MS);
  }

  function connect() {
    try {
      ws = new WebSocket(WS_URL);
    } catch {
      scheduleReconnect();
      return;
    }

    ws.onopen = () => {
      const user = Spicetify.Platform?.Session?.username || "";
      const product = Spicetify.Platform?.Session?.product || "";
      ws.send(JSON.stringify({ type: "hello", version: "1.0.0", user, product }));
    };

    ws.onmessage = async (event) => {
      let msg;
      try {
        msg = JSON.parse(event.data);
      } catch {
        return;
      }
      if (!msg || !msg.id || !msg.method) return;
      try {
        const result = await dispatch(msg.method, msg.params);
        ws.send(JSON.stringify({ id: msg.id, ok: true, result }));
      } catch (err) {
        ws.send(JSON.stringify({ id: msg.id, ok: false, error: String(err?.message || err) }));
      }
    };

    ws.onclose = () => {
      ws = null;
      scheduleReconnect();
    };

    ws.onerror = () => {
      try {
        ws?.close();
      } catch {}
    };
  }

  connect();
})();
