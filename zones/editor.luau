--
-- Personal and Educational Free License (PEF License / PEFL)
-- Version 1.0 - 2026-05-26
-- Copyright (c) 2026 Rubens Rainelli
--
-- Contact Details:
--   Email: rubens@rainelli.it
--   GitHub: https://github.com/RubensRainelli/
--   Tel: (+39) 342 811 5882
--
-- Personal and educational free use permitted.
-- Corporate, business or enterprise use prohibited without written authorization and fee.
-- The full license can be found in the LICENSE file.
--
-- editor.luau — editor interattivo delle zone (entry [[layer]] "editor")
--
-- Flusso:
--   daemon → bridge (evento editor.open) → noctalia.state.set("editor.open", ...)
--            + noctalia.layer.show("editor")
--   questa entry → legge lo stato, mostra la surface interattiva, gestisce
--   split/merge/divisori e invia editor.save / editor.cancel al daemon
--   (mailbox, vedi transport.luau). Il daemon chiude l'editor con l'evento
--   editor.closed → il bridge nasconde la layer.
--
-- LIMITI NOTI E WORKAROUND (documentati anche in README.md):
--
-- 1) TASTIERA: le [[layer]] di Noctalia 5.8.0 ricevono i tasti SOLO tramite
--    i controlli focusati: non esiste onKey globale per le layer (è solo dei
--    [[panel]] con capture_keys — tabella lifecycle della doc entries).
--    Workaround: un ui.input "key sink" focusato nella toolbar cattura i
--    tasti stampabili:
--      s    → split orizzontale (zona focus in due, sinistra/destra)
--      S    → split verticale   (zona focus in due, alto/basso; Shift+s)
--      d    → elimina la zona focus (con reflow: niente buchi)
--      m    → unisce la zona focus col suo sibling di split
--    Ad ogni tasto l'input viene ricreato vuoto (key nuova) così non accumula
--    testo e ri-cattura il focus; i click sulle zone ricreato l'input per
--    non perdere il focus tastiera.
--    ESC: non è un tasto stampabile (utf32=0) e il runtime dei controlli lo
--    scarta prima del key sink (lib/ui/controls/input.cpp: "Ignore non-text
--    keys that aren't handled below"). Qui è gestito in modo difensivo se
--    arriva come carattere \27; se il runtime non lo consegna, l'uscita resta
--    il pulsante Cancel (limite di piattaforma, non del plugin).
--
-- 2) FRECCE: i tasti freccia non sono stampabili, quindi non arrivano al key
--    sink. Il drag del divisore è disponibile via ui.slider (mouse) e via
--    pulsanti −/+ nella toolbar. Un eventuale supporto frecce reale richiederebbe
--    un'entry [[panel]] con capture_keys, escluso dai contratti congelati.
--
-- 3) PREVIEW: le zone sono disegnate in frazioni della usable area mappate sui
--    pixel logici dell'output (noctalia.outputs()). La layer editor viene
--    configurata (noctalia.layer.configure, margins) perché coincida con la
--    usable area: la toolbar NON copre più la barra Noctalia. La toolbar
--    occupa i primi TOOLBAR_H px in flow (48 px, ridotti da 56 per lasciare
--    più canvas alle zone): le zone sono disegnate nell'area restante
--    (proporzioni corrette, offset di TOOLBAR_H px rispetto alla posizione
--    reale a schermo: è una preview, le geometrie definitive sono calcolate
--    dal daemon).
--
-- 4) POSizionAMENTO ASSOLUTO: il sistema ui.* è flexbox; le zone usano
--    translateX/translateY (plugin_api 52) che compensano la posizione di
--    flow (somma delle altezze precedenti nella colonna).
--
-- INTERAZIONE STILE FANCYZONES — implementata con le API reali di Noctalia
-- 5.8.0 (doc declarative-ui). La superficie mouse è un ui.pixelStream
-- (plugin_api 40): è l'unico controllo con coordinate del puntatore
-- (onPointerMove/Down/Up/RightClick con x,y in 0..1). Il "companion
-- process" richiesto dal protocollo è il daemon Rust (daemon/companion.rs):
-- serve frame RGBA trasparenti, quindi il controllo è invisibile ma attivo;
-- la linea del mouse è un nodo ui.column translate-abile disegnato sopra.
--   FATTIBILE (implementato):
--     * Linea che segue il puntatore: onPointerMove → mousePos → nodo linea
--       (verticale di default). Click sinistro: split ALLA POSIZIONE del
--       click (splitAtPoint: il ratio nasce da dove clicchi, FancyZones).
--     * Click destro: onRightClick commuta la linea su orizzontale (split
--       alto/basso); il click sinistro taglia secondo l'asse attivo.
--     * Drag del divisore (CTRL+drag o drag semplice): onPointerDown/Move/Up
--       tracciano il drag; se il puntatore si move > 8 px dal down, il
--       divisore segue il mouse (moveDivider), altrimenti il gesto è un
--       click e taglia. I modificatori non servono per distinguerlo: la
--       soglia di movimento fa la differenza (CTRL+drag funziona).
--     * Split H/V con pulsanti dedicati + tasti s/S (key sink).
--     * Dimensione minima zona 200x200 px: clampRatioForMinSize impedisce
--       split/divisori che creerebbero metà < 200 px.
--     * Preview sempre visibile: dopo uno split il divisore è il confine fra
--       le due metà (border), con dimensioni live in px/% dentro ogni zona.
--   LIMITI RESIDUI (motivati, non aggirabili dalle layer):
--     * Hover sulle zone: il pixelStream sopra le zone intercetta il
--       puntatore, quindi onHover delle zone non scatta più (la linea del
--       mouse sostituisce l'feedback hover).
--     * Tastiera: le layer non hanno onKey globale; i tasti stampabili
--       arrivano solo al key sink (ui.input focusato). I modificatori non
--       sono tasti stampabili: CTRL non è rilevabile via tastiera, ma il
--       drag del divisore non lo richiede (vedi sopra).
--     * Il pulsante "×" dentro ogni zona resta esposto ma il pixelStream lo
--       copre: delete via pulsante toolbar o tasto d.

local Transport = require("./transport.luau")

-- ---------------------------------------------------------------------------
-- Stato locale dell'editor
-- ---------------------------------------------------------------------------

local zones = {} -- { {id, name, x, y, w, h}, ... } in frazioni 0..1
local focusedIndex = 1
local splitPair = nil -- { aId, bId, axis = "h"|"v", boxX, boxY, boxW, boxH }
local splitRatio = 0.5
local layoutId = nil
local layoutName = noctalia.tr("editor.layout_custom")
local inputKey = 0
local zoneCounter = 0
-- TOOLBAR_H: altezza della toolbar in flow. UNA riga da 40 px (ridotta da
-- 48 per avvicinare la toolbar al bordo superiore: richiesta utente "va
-- spostata più in alto"). I controlli stanno in una riga grazie a
-- controlSize "sm", gap/padding ridotti, slider 90 px, campi 72 px e label
-- verbose sostituite da tooltip. Il key sink NON è più in questa riga (era
-- la causa del troncamento a destra dopo "Cancel"): è un nodo nascosto
-- separato, vedi render().
local TOOLBAR_H = 40
-- Dimensione minima di una zona (px logici): FancyZones non permette zone
-- più piccole di 200x200. Applicata in splitFocused/moveDivider.
local MIN_ZONE_PX = 200

-- ---------------------------------------------------------------------------
-- Stringhe UI: i valori sono ora chiavi di traduzione risolte via
-- noctalia.tr() contro translations/<lang>.json (i18n nativo Noctalia).
-- ---------------------------------------------------------------------------

local STR = {
	title = noctalia.tr("editor.title"),
	unit_pct = noctalia.tr("editor.unit_pct"),
	unit_px = noctalia.tr("editor.unit_px"),
	width_ph = noctalia.tr("editor.width_placeholder"),
	height_ph = noctalia.tr("editor.height_placeholder"),
	apply = noctalia.tr("editor.apply"),
	apply_tooltip = noctalia.tr("editor.apply_tooltip"),
	unit_tooltip = noctalia.tr("editor.unit_tooltip"),
	split_h_tooltip = noctalia.tr("editor.split_h_tooltip"),
	split_v_tooltip = noctalia.tr("editor.split_v_tooltip"),
	merge_tooltip = noctalia.tr("editor.merge_tooltip"),
	delete_tooltip = noctalia.tr("editor.delete_tooltip"),
	save_tooltip = noctalia.tr("editor.save_tooltip"),
	cancel_tooltip = noctalia.tr("editor.cancel_tooltip"),
	layout_name_ph = noctalia.tr("editor.layout_name_placeholder"),
	layout_name_tooltip = noctalia.tr("editor.layout_name_tooltip"),
	zone_delete_tooltip = noctalia.tr("editor.zone_delete_tooltip"),
	focus_px = noctalia.tr("editor.focus_prefix"),
	px_suffix = noctalia.tr("editor.px_suffix"),
	invalid_dim = noctalia.tr("editor.invalid_dim"),
	no_usable_area = noctalia.tr("editor.no_usable_area"),
}

-- Unità di misura attiva per gli input delle dimensioni: "pct" oppure "px".
local unitMode = "pct"
-- Zona sotto il puntatore (onHover): border più spesso, stile FancyZones
-- ("il mouse ingrossa la linea di divisione"). nil = nessuna hover.
local hoveredZoneId = nil
-- Mouse (superficie pixelStream, vedi daemon/companion.rs):
--   mousePos: posizione del puntatore in frazioni 0..1 sul frame (= area
--             zone); nil = nessuna posizione nota (nessuna linea disegnata).
--   splitAxis: asse della linea del mouse: "h" = linea verticale (il click
--             split in due metà sinistra/destra), "v" = linea orizzontale
--             (split alto/basso). Il click destro commuta.
--   companionSocket: path del socket companion del daemon (payload
--             editor.open); nil = pixelStream assente (fallback: solo click
--             sulle zone, niente split alla posizione).
--   dragState: drag del divisore in corso {startX, startY, lastX, lastY,
--             moved}. Un drag (long press + movimento) sposta il divisore;
--             un click senza movimento dipende dai modificatori (Issue 5):
--             normale → seleziona zona, Shift+click → split alla posizione,
--             Ctrl+click → elimina zona.
local mousePos = nil
local splitAxis = "h"
local companionSocket = nil
local dragState = nil
-- Modificatori tastiera (Issue 5): tracciati via onKeyEvent del pixelStream.
-- true mentre il modificatore è premuto. Funzionano solo quando il
-- pixelStream ha il focus tastiera (dopo il primo click sulla superficie):
-- i pointer event di Noctalia NON portano i modificatori (PointerData ha
-- solo localX/localY/pressed/button, verificato in
-- src/scripting/ui/pixel_stream_view.cpp del repo ufficiale).
local shiftHeld = false
local ctrlHeld = false
-- Hover sul divisore (Issue 4): il puntatore è vicino al divisore attivo?
-- In tal caso il divisore viene disegnato spesso e lampeggiante (blinkOn
-- alternato da update()).
local dividerHovered = false
local blinkOn = false
local blinkCounter = 0
-- Usable area dell'output di riferimento ({x,y,w,h} in px logici), ricevuta
-- dal daemon nell'evento editor.open. Serve per la conversione px↔frazione.
local usableArea = nil
-- True dopo il primo avviso di fallback (usable area non ricevuta dal
-- daemon): evita notifiche ripetute a ogni apertura dell'editor.
local warnedNoUsableArea = false
-- Testo corrente dei campi dimensione (aggiornato da onChange, usato da
-- "Applica" e da onSubmit).
local dimWText = ""
local dimHText = ""

local BUILTIN_IDS = {
	["rows-1"] = true,
	["rows-2"] = true,
	["rows-3"] = true,
	["columns-1"] = true,
	["columns-2"] = true,
	["columns-3"] = true,
	["grid-2x2"] = true,
	["grid-3x3"] = true,
	["priority-grid"] = true,
	["focus"] = true,
}

-- ---------------------------------------------------------------------------
-- Helper
-- ---------------------------------------------------------------------------

local function nextZoneId()
	zoneCounter = zoneCounter + 1
	return "z" .. zoneCounter
end

local function findZoneIndex(id)
	for i, z in ipairs(zones) do
		if z.id == id then
			return i
		end
	end
	return nil
end

--- Zona con l'id dato (o nil). Usata da applyDividerRatio per ridimensionare
--- tutte le zone di un divisore senza passare dagli indici.
local function zoneById(id)
	local i = findZoneIndex(id)
	return i and zones[i] or nil
end

--- Ritorna l'indice (1-based) della zona che contiene il punto (fx, fy),
--- oppure nil. Usato dal click mouse (selezione/split/delete alla posizione).
local function findZoneAt(fx, fy)
	for i, z in ipairs(zones) do
		if fx >= z.x and fx < z.x + z.w and fy >= z.y and fy < z.y + z.h then
			return i
		end
	end
	return nil
end

-- Dimensione logica dell'output su cui questa istanza editor sta disegnando.
local function outputSize()
	local name = layer.outputName and layer.outputName() or nil
	local outputs = noctalia.outputs() or {}
	for _, o in ipairs(outputs) do
		if name == nil or o.name == name then
			return tonumber(o.width) or 1920, tonumber(o.height) or 1080
		end
	end
	return 1920, 1080
end

-- ---------------------------------------------------------------------------
-- Conversione px ↔ frazione (usa la usable area fornita dal daemon)
-- ---------------------------------------------------------------------------
--
-- Le zone sono memorizzate in frazioni 0..1 della usable area. Per mostrare
-- o impostare dimensioni in px si usa la usable area dell'output di
-- riferimento (es. 3440x1360+0+34 su DP-1):
--   px → frazione:  frazione = px / usable_area.asse
--   frazione → px:  px = frazione * usable_area.asse
-- Se il daemon non ha fornito la usable area (payload editor.open senza
-- campo), si ripiega sulla dimensione logica dell'output (noctalia.outputs)
-- con un avviso: la conversione resta coerente ma non tiene conto della barra.

local function usableW()
	if type(usableArea) == "table" and (tonumber(usableArea.w) or 0) > 0 then
		return tonumber(usableArea.w)
	end
	local ow = select(1, outputSize())
	return ow
end

local function usableH()
	if type(usableArea) == "table" and (tonumber(usableArea.h) or 0) > 0 then
		return tonumber(usableArea.h)
	end
	local _, oh = outputSize()
	return oh
end

--- px logici → frazione della usable area (asse orizzontale).
local function pxToFracW(px)
	return (tonumber(px) or 0) / usableW()
end

--- px logici → frazione della usable area (asse verticale).
local function pxToFracH(px)
	return (tonumber(px) or 0) / usableH()
end

--- Frazione della usable area → px logici (asse orizzontale).
local function fracToPxW(f)
	return (tonumber(f) or 0) * usableW()
end

--- Frazione della usable area → px logici (asse verticale).
local function fracToPxH(f)
	return (tonumber(f) or 0) * usableH()
end

--- BUGFIX "divisore sbagliato": raccoglie TUTTE le zone che toccano una
--- linea divisore (bordo condiviso) e le classifica nei due lati della
--- linea. axis = "h": linea verticale a x=edge → sideA = zone a sinistra
--- (il loro bordo destro è sulla linea), sideB = zone a destra (il loro
--- bordo sinistro è sulla linea). axis = "v": linea orizzontale a y=edge →
--- sideA = sopra, sideB = sotto. Ritorna {axis, sideA, sideB, boxLo, boxHi,
--- spanLo, spanHi} o nil se nessun bordo coincide con la linea. Serve così
--- applyDividerRatio per ridimensionare tutte le zone toccate dalla linea,
--- non solo una coppia (dopo un secondo taglio i lati hanno span diversi).
local function collectDividerSides(axis, edge)
	local tol = (axis == "h") and (2 / usableW()) or (2 / usableH())
	local sideA, sideB = {}, {}
	local boxLo, boxHi = math.huge, -math.huge
	local spanLo, spanHi = math.huge, -math.huge
	for _, z in ipairs(zones) do
		if axis == "h" then
			-- Linea verticale: bordo destro di una zona (= sideA) o bordo
			-- sinistro di un'altra (= sideB) coincide con la linea.
			if math.abs((z.x + z.w) - edge) <= tol then
				table.insert(sideA, z.id)
				boxLo = math.min(boxLo, z.x); boxHi = math.max(boxHi, z.x + z.w)
				spanLo = math.min(spanLo, z.y); spanHi = math.max(spanHi, z.y + z.h)
			elseif math.abs(z.x - edge) <= tol then
				table.insert(sideB, z.id)
				boxLo = math.min(boxLo, z.x); boxHi = math.max(boxHi, z.x + z.w)
				spanLo = math.min(spanLo, z.y); spanHi = math.max(spanHi, z.y + z.h)
			end
		else
			-- Linea orizzontale: bordo basso di una zona (= sideA) o bordo
			-- alto di un'altra (= sideB) coincide con la linea.
			if math.abs((z.y + z.h) - edge) <= tol then
				table.insert(sideA, z.id)
				boxLo = math.min(boxLo, z.y); boxHi = math.max(boxHi, z.y + z.h)
				spanLo = math.min(spanLo, z.x); spanHi = math.max(spanHi, z.x + z.w)
			elseif math.abs(z.y - edge) <= tol then
				table.insert(sideB, z.id)
				boxLo = math.min(boxLo, z.y); boxHi = math.max(boxHi, z.y + z.h)
				spanLo = math.min(spanLo, z.x); spanHi = math.max(spanHi, z.x + z.w)
			end
		end
	end
	if #sideA == 0 or #sideB == 0 then
		return nil
	end
	return { axis = axis, sideA = sideA, sideB = sideB,
		boxLo = boxLo, boxHi = boxHi, spanLo = spanLo, spanHi = spanHi }
end

--- Issue 3 + BUGFIX "divisore sbagliato": trova il divisore sotto il
--- puntatore. Scansiona le coppie di zone adiacenti (che condividono un
--- bordo) e ritorna il divisore più vicino a (fx, fy) entro 16 px logici.
--- A DIFFERENZA della versione precedente NON richiede span uguali: basta
--- che i span si sovrappongano, così un divisore resta individuabile anche
--- dopo un secondo taglio perpendicolare (lati con altezze/larghezze
--- diverse). Il descriptor riporta sideA/sideB (tutte le zone toccate dalla
--- linea) così il drag ridimensiona esattamente quelle zone.
local function findDividerAt(fx, fy)
	local threshPx = 16
	local edgeTolPx = 2
	local best, bestDist = nil, math.huge
	for i = 1, #zones do
		for j = i + 1, #zones do
			local a, b = zones[i], zones[j]
			-- Divisore verticale (axis "h"): il bordo destro di una tocca il
			-- bordo sinistro dell'altra; gli span verticali devono sovrapporsi.
			local vEdge
			if math.abs((a.x + a.w) - b.x) * usableW() <= edgeTolPx then
				vEdge = a.x + a.w
			elseif math.abs((b.x + b.w) - a.x) * usableW() <= edgeTolPx then
				vEdge = b.x + b.w
			end
			if vEdge then
				local sides = collectDividerSides("h", vEdge)
				if sides and fy >= sides.spanLo - threshPx / usableH()
					and fy <= sides.spanHi + threshPx / usableH() then
					local d = math.abs(fx - vEdge) * usableW()
					if d <= threshPx and d < bestDist then
						bestDist = d
						sides.edge = vEdge
						sides.aId = a.id
						sides.bId = b.id
						best = sides
					end
				end
			end
			-- Divisore orizzontale (axis "v"): il bordo basso di una tocca il
			-- bordo alto dell'altra; gli span orizzontali devono sovrapporsi.
			local hEdge
			if math.abs((a.y + a.h) - b.y) * usableH() <= edgeTolPx then
				hEdge = a.y + a.h
			elseif math.abs((b.y + b.h) - a.y) * usableH() <= edgeTolPx then
				hEdge = b.y + b.h
			end
			if hEdge then
				local sides = collectDividerSides("v", hEdge)
				if sides and fx >= sides.spanLo - threshPx / usableW()
					and fx <= sides.spanHi + threshPx / usableW() then
					local d = math.abs(fy - hEdge) * usableH()
					if d <= threshPx and d < bestDist then
						bestDist = d
						sides.edge = hEdge
						sides.aId = a.id
						sides.bId = b.id
						best = sides
					end
				end
			end
		end
	end
	if not best then
		return nil
	end
	-- Costruisci il descriptor completo (box + ratio + membri dei lati).
	if best.axis == "h" then
		local span = best.boxHi - best.boxLo
		return { aId = best.aId, bId = best.bId, axis = "h",
			boxX = best.boxLo, boxW = span,
			boxY = best.spanLo, boxH = best.spanHi - best.spanLo,
			ratio = (span > 0) and ((best.edge - best.boxLo) / span) or 0.5,
			sideA = best.sideA, sideB = best.sideB }
	else
		local span = best.boxHi - best.boxLo
		return { aId = best.aId, bId = best.bId, axis = "v",
			boxX = best.spanLo, boxW = best.spanHi - best.spanLo,
			boxY = best.boxLo, boxH = span,
			ratio = (span > 0) and ((best.edge - best.boxLo) / span) or 0.5,
			sideA = best.sideA, sideB = best.sideB }
	end
end

--- Dimensione di una zona nell'unità attiva: px (arrotondati) oppure %
--- (una cifra decimale). Usata per i campi input e per il display.
local function zoneDimInUnit(z, which)
	-- which = "w" oppure "h"
	local frac = tonumber(which == "w" and z.w or z.h) or 0
	if unitMode == "px" then
		local px = which == "w" and fracToPxW(frac) or fracToPxH(frac)
		return tostring(math.floor(px + 0.5))
	end
	-- pct: frazione → percentuale con una cifra decimale.
	return tostring(math.floor(frac * 1000 + 0.5) / 10)
end

--- Applica un valore digitato (testo) alla dimensione di una zona,
--- convertendolo in frazione secondo l'unità attiva. Ritorna true se il
--- valore è stato applicato.
local function applyDimToZone(z, text, which)
	local n = tonumber(text)
	if not n or n <= 0 then
		return false
	end
	local frac
	if unitMode == "px" then
		frac = which == "w" and pxToFracW(n) or pxToFracH(n)
	else
		frac = n / 100
	end
	-- Clamp: la frazione deve restare 0..1 (il daemon valida x+w ≤ 1).
	frac = math.clamp(frac, 0.001, 1)
	-- Dimensione minima FancyZones (200x200 px): una zona non può scendere
	-- sotto MIN_ZONE_PX su nessun asse, nemmeno via input digitato. Se l'asse
	-- dell'area usable è più piccolo di MIN_ZONE_PX il clamp non si applica.
	local axisPx = (which == "w") and usableW() or usableH()
	if axisPx >= MIN_ZONE_PX then
		local minFrac = MIN_ZONE_PX / axisPx
		if frac < minFrac then
			frac = minFrac
		end
	end
	if which == "w" then
		z.w = frac
	else
		z.h = frac
	end
	return true
end

-- ---------------------------------------------------------------------------
-- Operazioni (tutte passano da qui: mouse e tastiera convergono su queste)
-- ---------------------------------------------------------------------------
--
-- `render` è dichiarato in forward (come in panel.luau) perché le operazioni
-- qui sotto lo chiamano dopo ogni modifica: così il display delle dimensioni
-- in px si aggiorna in tempo reale durante il drag del divisore, non solo al
-- release. La definizione effettiva è più avanti (sezione Render).

local render

local function focusZone(i)
	if i >= 1 and i <= #zones then
		focusedIndex = i
		-- Cambiando zona focus i campi dimensione vengono ricreati con i
		-- valori della nuova zona: azzera il testo memorizzato per non
		-- lasciare che "Applica" usi un valore stantio.
		dimWText = nil
		dimHText = nil
		-- Ricrea il key sink: ri-cattura il focus tastiera dopo il click.
		inputKey = inputKey + 1
		render()
	end
end

--- Clamp di un ratio di split perché entrambe le metà restino >= MIN_ZONE_PX.
--- Ritorna nil se la box è troppo piccola per essere splittata (< 2*MIN_ZONE_PX):
--- in FancyZones una zona non può scendere sotto i 200x200 px.
local function clampRatioForMinSize(boxPx, ratio)
	if (boxPx or 0) < 2 * MIN_ZONE_PX then
		return nil
	end
	local minRatio = MIN_ZONE_PX / boxPx
	return math.clamp(ratio or 0.5, minRatio, 1 - minRatio)
end

local function splitFocused(axis)
	if #zones == 0 then
		return
	end
	local z = zones[focusedIndex]
	if not z then
		return
	end
	-- Dimensione minima FancyZones: la zona deve misurare almeno 2*MIN_ZONE_PX
	-- nella direzione dello split, altrimenti le due metà sarebbero < 200 px.
	local ratio
	if axis == "h" then
		ratio = clampRatioForMinSize(fracToPxW(z.w), splitRatio)
	else
		ratio = clampRatioForMinSize(fracToPxH(z.h), splitRatio)
	end
	if not ratio then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.zone_too_small", { min = tostring(MIN_ZONE_PX) }))
		return
	end
	local a, b
	if axis == "h" then
		a = { id = nextZoneId(), name = z.name, x = z.x, y = z.y, w = z.w * ratio, h = z.h }
		b = { id = nextZoneId(), name = z.name, x = z.x + z.w * ratio, y = z.y, w = z.w * (1 - ratio), h = z.h }
	else
		a = { id = nextZoneId(), name = z.name, x = z.x, y = z.y, w = z.w, h = z.h * ratio }
		b = { id = nextZoneId(), name = z.name, x = z.x, y = z.y + z.h * ratio, w = z.w, h = z.h * (1 - ratio) }
	end
	-- Sostituisci la zona focus con le due nuove.
	table.remove(zones, focusedIndex)
	table.insert(zones, focusedIndex, b)
	table.insert(zones, focusedIndex, a)
	splitPair = {
		aId = a.id,
		bId = b.id,
		axis = axis,
		boxX = z.x,
		boxY = z.y,
		boxW = z.w,
		boxH = z.h,
		ratio = ratio,
		-- sideA = lato "iniziale" (a: sinistra/semplice), sideB = lato
		-- "finale" (b: destra/sotto). applyDividerRatio usa queste liste per
		-- ridimensionare le zone giuste anche con più di due zone a bordo.
		sideA = { a.id },
		sideB = { b.id },
	}
	splitRatio = ratio
	focusedIndex = focusedIndex -- la zona A è ora in focusedIndex
	inputKey = inputKey + 1
	render()
end

--- Applica un ratio a un divisore (descriptor di findDividerAt o splitPair):
--- aggiorna la geometria di TUTTE le zone il cui bordo sta sulla linea del
--- divisore. Issue 1: il clamp (margine 0.05..0.95 + MIN_ZONE_PX per metà)
--- vive qui; se il divisore è quello attivo (splitPair) anche splitRatio
--- viene aggiornato, così hover, pulsanti toolbar e drag restano coerenti.
--- BUGFIX "divisore sbagliato": invece della sola coppia (aId, bId) si
--- usano sideA/sideB (tutte le zone con un bordo sulla linea), così il drag
--- ridimensiona esattamente le zone che QUEL divisore tocca, anche quando un
--- lato è formato da più zone (es. dopo un secondo taglio perpendicolare).
local function applyDividerRatio(div, ratio)
	if not div then
		return
	end
	local boxPx = div.axis == "h" and fracToPxW(div.boxW) or fracToPxH(div.boxH)
	local lo, hi = 0.05, 0.95
	if (boxPx or 0) >= 2 * MIN_ZONE_PX then
		local minRatio = MIN_ZONE_PX / boxPx
		lo = math.max(lo, minRatio)
		hi = math.min(hi, 1 - minRatio)
	end
	local r = math.clamp(ratio or 0.5, lo, hi)
	div.ratio = r
	if div == splitPair then
		splitRatio = r
	end
	-- Posizione della linea dopo il drag (frazione della usable area).
	local newEdge
	if div.axis == "h" then
		newEdge = div.boxX + div.boxW * r
	else
		newEdge = div.boxY + div.boxH * r
	end
	if div.sideA and div.sideB then
		-- sideA: zone il cui bordo finale è sulla linea → seguono la linea
		-- (bordo iniziale fisso). sideB: zone il cui bordo iniziale è sulla
		-- linea → il bordo iniziale si sposta, quello opposto resta fisso.
		for _, id in ipairs(div.sideA) do
			local z = zoneById(id)
			if z then
				if div.axis == "h" then
					z.w = math.max(newEdge - z.x, 0.001)
				else
					z.h = math.max(newEdge - z.y, 0.001)
				end
			end
		end
		for _, id in ipairs(div.sideB) do
			local z = zoneById(id)
			if z then
				if div.axis == "h" then
					local oldRight = z.x + z.w
					z.x = newEdge
					z.w = math.max(oldRight - newEdge, 0.001)
				else
					local oldBottom = z.y + z.h
					z.y = newEdge
					z.h = math.max(oldBottom - newEdge, 0.001)
				end
			end
		end
	else
		-- Fallback difensivo (descriptor senza lati): vecchia logica a coppia.
		local ai = findZoneIndex(div.aId)
		local bi = findZoneIndex(div.bId)
		if ai and bi then
			local a, b = zones[ai], zones[bi]
			if div.axis == "h" then
				a.w = div.boxW * r
				b.w = div.boxW * (1 - r)
				b.x = div.boxX + a.w
			else
				a.h = div.boxH * r
				b.h = div.boxH * (1 - r)
				b.y = div.boxY + a.h
			end
		end
	end
	inputKey = inputKey + 1
	render()
end

local function moveDivider(delta)
	if not splitPair then
		return
	end
	applyDividerRatio(splitPair, splitRatio + delta)
end

local function mergeFocused()
	if not splitPair then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.no_split_pair"))
		return
	end
	local ai = findZoneIndex(splitPair.aId)
	local bi = findZoneIndex(splitPair.bId)
	if not ai or not bi then
		splitPair = nil
		return
	end
	-- Unione = bounding box della coppia (il daemon lo tratta come bbox).
	local a, b = zones[ai], zones[bi]
	local minX = math.min(a.x, b.x)
	local minY = math.min(a.y, b.y)
	local maxX = math.max(a.x + a.w, b.x + b.w)
	local maxY = math.max(a.y + a.h, b.y + b.h)
	local keepIndex = math.min(ai, bi)
	local removeIndex = math.max(ai, bi)
	zones[keepIndex] = { id = a.id, name = a.name, x = minX, y = minY, w = maxX - minX, h = maxY - minY }
	table.remove(zones, removeIndex)
	splitPair = nil
	focusedIndex = math.min(focusedIndex, #zones)
	inputKey = inputKey + 1
	render()
end

--- Reflow dopo una cancellazione: le zone rimanenti vengono ri-tesellate a
--- griglia (rows = ceil(sqrt(n)), ogni riga tesa su tutta la larghezza) così
--- non resta mai un'area senza zone (niente "buchi" dopo un delete).
local function reflowZones()
	local n = #zones
	if n == 0 then
		return
	end
	-- Griglia: con 1-2 zone una sola riga (affiancate, come si aspetta dopo
	-- la cancellazione di una zona centrale); altrimenti rows = ceil(sqrt(n)).
	local rows
	if n <= 2 then
		rows = 1
	else
		rows = math.ceil(math.sqrt(n))
	end
	local cols = math.ceil(n / rows)
	local idx = 1
	for r = 0, rows - 1 do
		local inRow = math.min(cols, n - r * cols)
		if inRow > 0 then
			local y = r / rows
			local h = 1 / rows
			for c = 0, inRow - 1 do
				local z = zones[idx]
				if z then
					z.x = c / inRow
					z.y = y
					z.w = 1 / inRow
					z.h = h
				end
				idx = idx + 1
			end
		end
	end
end

--- Elimina la zona all'indice i (1-based) e ricompone le rimanenti (reflow).
--- Usata sia dal pulsante Delete/tasto d (deleteFocused) sia dal pulsante "×"
--- dentro ogni zona (click mouse diretto).
local function deleteZoneAt(i)
	if #zones <= 1 then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.cannot_delete_last_zone"))
		return
	end
	if i < 1 or i > #zones then
		return
	end
	table.remove(zones, i)
	-- Il reflow cambia la geometria di tutte le zone: una coppia di split
	-- non ha più senso (il divisore non corrisponde più a nessun confine).
	splitPair = nil
	reflowZones()
	if focusedIndex > #zones then
		focusedIndex = #zones
	end
	inputKey = inputKey + 1
	render()
end

local function deleteFocused()
	-- Issue 2: la delete targeting la zona SOTTO IL PUNTATORE (ultima
	-- posizione mouse nota sul pixelStream), non l'ultima zona creata/focusata.
	-- Fallback alla zona focusata se il puntatore non è su nessuna zona
	-- (es. mouse mai passato sulla superficie o fuori dalle zone).
	local idx = focusedIndex
	if mousePos then
		local under = findZoneAt(mousePos.x, mousePos.y)
		if under then
			idx = under
		end
	end
	deleteZoneAt(idx)
end

--- Applica alle dimensioni della zona focus i testi digitati nei campi
--- (dimWText/dimHText), convertendoli in frazione secondo l'unità attiva.
--- Chiamata dal pulsante "Applica" e dall'Invio (onSubmit) nei campi.
local function applyStoredDims()
	local z = zones[focusedIndex]
	if not z then
		return
	end
	local changed = false
	if dimWText ~= nil and dimWText ~= "" then
		if applyDimToZone(z, dimWText, "w") then
			changed = true
		else
			noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.invalid_dim_width", { value = tostring(dimWText) }))
		end
	end
	if dimHText ~= nil and dimHText ~= "" then
		if applyDimToZone(z, dimHText, "h") then
			changed = true
		else
			noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.invalid_dim_height", { value = tostring(dimHText) }))
		end
	end
	if changed then
		-- Azzera i testi memorizzati: i campi vengono ricreati (key nuova)
		-- con i valori aggiornati della zona.
		dimWText = nil
		dimHText = nil
		inputKey = inputKey + 1
		render()
	end
end

local function buildLayout()
	-- Editing su layout built-in → sempre un layout custom nuovo (id riservato
	-- non riutilizzabile): suffisso "-custom".
	local baseId = layoutId or "canvas-custom"
	local id
	if BUILTIN_IDS[baseId] then
		id = baseId .. "-custom"
	else
		id = baseId
	end
	local outZones = {}
	for i, z in ipairs(zones) do
		table.insert(outZones, {
			id = z.id,
			name = z.name or noctalia.tr("editor.zone_name", { index = i }),
			unit = "fraction",
			x = z.x,
			y = z.y,
			w = z.w,
			h = z.h,
		})
	end
	return {
		id = id,
		name = layoutName,
		type = "canvas",
		zones = outZones,
		spacing = { around = 8, between = 8 },
		source = "custom",
	}
end

local function save()
	local layout = buildLayout()
	local ok = Transport.request("editor.save", { layout = layout }, function(resp)
		if resp and resp.err then
			noctalia.notifyError("Umbriel FancyZones", noctalia.tr("editor.save_rejected", { error = tostring(resp.err) }))
		end
		-- In caso di successo il daemon pusha editor.closed → il bridge nasconde.
	end)
	if not ok then
		noctalia.notifyError("Umbriel FancyZones", noctalia.tr("editor.mailbox_write_failed"))
	end
end

local function cancel()
	Transport.request("editor.cancel", {})
	-- Il daemon pusha editor.closed → il bridge nasconde la layer.
end

-- ---------------------------------------------------------------------------
-- Mouse (superficie pixelStream): callback a oggetti funzione STABILI.
-- ---------------------------------------------------------------------------
--
-- Le callback dei nodi pixelStream sono closures create UNA SOLA VOLTA a
-- livello di modulo e passate come oggetto funzione: se a ogni render si
-- creassero closure nuove, Noctalia considererebbe "callbacks changed" e
-- cancellerebbe il drag in corso (onPointerCancel, doc declarative-ui
-- §Pixel streams). Catturano gli stati del modulo come upvalue.

--- Split alla posizione del click (stile FancyZones): la zona sotto il
--- puntatore viene splittata con il divisore esattamente nel punto
--- cliccato (il ratio nasce dalla posizione, non dal valore 0.5).
local function splitAtPoint(fx, fy)
	local idx = findZoneAt(fx, fy)
	if idx and idx ~= focusedIndex then
		focusZone(idx)
	end
	local z = zones[focusedIndex]
	if not z then
		return
	end
	local ratio
	if splitAxis == "h" then
		ratio = clampRatioForMinSize(fracToPxW(z.w), (fx - z.x) / z.w)
	else
		ratio = clampRatioForMinSize(fracToPxH(z.h), (fy - z.y) / z.h)
	end
	if not ratio then
		noctalia.notify("Umbriel FancyZones", noctalia.tr("editor.zone_too_small", { min = tostring(MIN_ZONE_PX) }))
		return
	end
	splitRatio = ratio
	splitFocused(splitAxis)
end

local function updateDividerHover(fx, fy)
	-- Issue 3 + 4: il divisore sotto il puntatore (entro 16 px logici)
	-- DIVENTA quello attivo (splitPair): drag, evidenziazione lampeggiante
	-- e pulsanti toolbar seguono il mouse, non l'ultima split. findDividerAt
	-- trova il divisore tra due zone adiacenti più vicino al puntatore.
	local div = findDividerAt(fx, fy)
	if div then
		if not (splitPair and splitPair.aId == div.aId and splitPair.bId == div.bId) then
			splitPair = div
			splitRatio = div.ratio
		end
		dividerHovered = true
	else
		dividerHovered = false
	end
end

local _fzPointerMove = function(x, y)
	local fx = tonumber(x)
	local fy = tonumber(y)
	if not fx or not fy then
		return
	end
	mousePos = { x = fx, y = fy }
	if dragState then
		local threshX = 8 / usableW()
		local threshY = 8 / usableH()
		if math.abs(fx - dragState.startX) > threshX or math.abs(fy - dragState.startY) > threshY then
			dragState.moved = true
		end
		-- Issue 1: posizionamento ASSOLUTO, non delta incrementali. La
		-- posizione del divisore è (puntatore - offset di presa) mappata
		-- sulla box dello split: il divisore segue il puntatore esattamente,
		-- senza drift da clamp (che con i delta accumulava slack: il
		-- divisore si fermava e poi "recuperava" al ritorno) né da eventi
		-- persi/coalescesi dal runtime.
		if dragState.moved and splitPair then
			if splitPair.axis == "h" then
				if splitPair.boxW > 0 then
					local target = (fx - (dragState.grabOffset or 0) - splitPair.boxX) / splitPair.boxW
					applyDividerRatio(splitPair, target)
				end
			else
				if splitPair.boxH > 0 then
					local target = (fy - (dragState.grabOffset or 0) - splitPair.boxY) / splitPair.boxH
					applyDividerRatio(splitPair, target)
				end
			end
		end
		dragState.lastX = fx
		dragState.lastY = fy
	else
		-- Hover sul divisore: evidenzialo quando il puntatore gli è vicino
		-- (e faccelo diventare il divisore attivo per il drag).
		updateDividerHover(fx, fy)
	end
	render()
end

local _fzPointerDown = function(x, y)
	local fx = tonumber(x)
	local fy = tonumber(y)
	if not fx or not fy then
		return
	end
	-- Issue 3: il drag targeting il divisore SOTTO IL PUNTATORE (entro
	-- 16 px), non per forza l'ultima split. Se trovato, diventa il divisore
	-- attivo (splitPair) così evidenziazione e pulsanti toolbar restano
	-- coerenti con quello che si sta trascinando.
	local div = findDividerAt(fx, fy)
	if div then
		splitPair = div
		splitRatio = div.ratio
	end
	-- Issue 1: offset di presa = distanza puntatore→divisore al momento del
	-- down. Durante il drag la posizione del divisore è una funzione ASSOLUTA
	-- della posizione del puntatore (vedi _fzPointerMove): niente drift.
	local grabOffset = nil
	if splitPair then
		if splitPair.axis == "h" then
			grabOffset = fx - (splitPair.boxX + splitPair.boxW * splitRatio)
		else
			grabOffset = fy - (splitPair.boxY + splitPair.boxH * splitRatio)
		end
	end
	dragState = { startX = fx, startY = fy, lastX = fx, lastY = fy, moved = false, grabOffset = grabOffset }
end

local _fzPointerUp = function(x, y)
	local fx = tonumber(x)
	local fy = tonumber(y)
	local wasDrag = dragState and dragState.moved
	dragState = nil
	if wasDrag then
		render()
		return
	end
	-- Click (senza drag): l'azione dipende dai modificatori tenuti premuti
	-- (Issue 5, tracciati via onKeyEvent del pixelStream):
	--   click normale  → seleziona la zona sotto il puntatore;
	--   Shift+click    → split alla posizione del puntatore;
	--   Ctrl+click     → elimina la zona sotto il puntatore.
	-- Se i modificatori non sono tracciabili (vedi header), il click
	-- normale seleziona: lo split resta disponibile via pulsanti toolbar e
	-- tasti s/S, l'eliminazione via pulsante ×/d.
	if fx and fy then
		if ctrlHeld then
			local idx = findZoneAt(fx, fy)
			if idx then
				deleteZoneAt(idx)
			end
		elseif shiftHeld then
			splitAtPoint(fx, fy)
		else
			local idx = findZoneAt(fx, fy)
			if idx then
				focusZone(idx)
			end
		end
	end
end

local _fzPointerCancel = function()
	dragState = nil
end

local _fzPointerRightClick = function(_x, _y)
	-- Click destro: commuta l'orientamento della linea (verticale ↔
	-- orizzontale); il click sinistro taglia secondo l'asse attivo.
	splitAxis = (splitAxis == "h") and "v" or "h"
	render()
end

-- ---------------------------------------------------------------------------
-- Tastiera via pixelStream (Issue 2 + 5)
-- ---------------------------------------------------------------------------
--
-- Il pixelStream dichiara onTextInput/onKeyEvent: cliccandolo diventa
-- focusabile e riceve i tasti (doc declarative-ui §Pixel streams →
-- "Keyboard"). onTextInput riceve i tasti stampabili (niente Ctrl/Alt);
-- onKeyEvent riceve tutti gli altri come chord ("Escape", "BackSpace",
-- "Ctrl+c", ...). Questo è l'UNICO meccanismo di Noctalia 5.8.0 per
-- ricevere Esc e i modificatori: le layer non hanno onKey globale e
-- ui.input scarta i tasti non-stampabili.

-- Forward: onKeyChar è definito più avanti (sezione Key sink); le closure
-- qui sotto lo catturano come upvalue, quindi serve la dichiarazione.
local onKeyChar

local _fzTextInput = function(text)
	onKeyChar(text)
end

local _fzKeyEvent = function(chord, pressed)
	chord = tostring(chord or "")
	local isDown = (pressed == "true" or pressed == true)
	-- Il chord è "[Ctrl+][Alt+][Shift+][Super+]<KeyName>": il nome tasto è
	-- l'ultimo token dopo "+". Parse così gestisce anche i modificatori multipli
	-- (es. "Ctrl+Shift+Shift_L"). Le combo con un tasto (es. "Ctrl+c") hanno
	-- keyName != modificatore, quindi non toccano lo stato.
	local keyName = chord:match("([^+]+)$") or chord
	-- Esc chiude l'editor come il pulsante Cancel (anche con modificatori).
	if keyName == "Escape" then
		if isDown then
			cancel()
		end
		return
	end
	-- Tracciamento modificatori (best effort): la pressione di un modificatore
	-- da solo arriva come chord il cui keyName è il modificatore stesso
	-- (Control_L/R, Shift_L/R). keyChordToString (lib/core/input/key_chord.cpp)
	-- antepone i modificatori già tenuti, quindi "Ctrl+Control_L" quando Ctrl
	-- è premuto da solo, "Ctrl+Shift+Shift_L" se Ctrl+Shift sono tenuti.
	if keyName == "Control_L" or keyName == "Control_R" then
		ctrlHeld = isDown
	elseif keyName == "Shift_L" or keyName == "Shift_R" then
		shiftHeld = isDown
	end
end

-- ---------------------------------------------------------------------------
-- Key sink (tastiera): l'input hidden (vedi render()) ha key FISSA e
-- focus=true: cattura il focus una sola volta alla creazione (doc
-- declarative-ui §Focus: "grabs keyboard focus once, when the control is
-- created, never on later re-renders"). Non viene più ricreato a ogni
-- tasto: lo faceva prima, ma così rubava il focus al pixelStream dopo il
-- primo click, impedendo a onKeyEvent di ricevere Esc/modificatori.
-- ---------------------------------------------------------------------------

onKeyChar = function(text)
	if type(text) ~= "string" or text == "" then
		return
	end
	-- Esc difensivo: se il runtime consegna ESC come carattere (\27), esce
	-- dall'editor come il pulsante Cancel. (Nota: su Noctalia 5.8.0 le layer
	-- non hanno onKey globale e il key sink riceve solo tasti stampabili,
	-- quindi nella pratica Esc può non arrivare mai: vedi header.)
	if text:find("\27", 1, true) then
		cancel()
		return
	end
	local ch = text:sub(-1)
	if ch == "s" then
		splitFocused("h")
	elseif ch == "S" then
		splitFocused("v")
	elseif ch == "d" then
		deleteFocused()
	elseif ch == "m" then
		mergeFocused()
	else
		inputKey = inputKey + 1
		return
	end
	inputKey = inputKey + 1
end

-- ---------------------------------------------------------------------------
-- Render
-- ---------------------------------------------------------------------------

render = function()
	-- Canvas di mappatura: la usable area se la layer le coincide (margins
	-- applicati da applyUsableAreaMargins), altrimenti l'output logico.
	-- usableW/usableH implementano già questo fallback.
	local ow, oh = usableW(), usableH()
	local areaH = oh

	-- Toolbar (PRIMO figlio: flow y=0, posizione naturale in alto).
	-- Le zone usano translateY per partire da y=0 e non la coprono.
	local focused = zones[focusedIndex]
	local primary = noctalia.getColor("primary") or "#4f9dde"

	-- Toolbar: UNA riga (richiesta utente: nessun offset verticale, tutto
	-- visibile). Per far stare tutti i controlli in una riga: controlSize
	-- "sm", gap/padding ridotti, slider e campi più stretti, label verbose
	-- sostituite da tooltip (titolo focus rimosso: la zona focus è già
	-- evidenziata e mostra le proprie dimensioni). La row si estende su tutta
	-- la larghezza disponibile (il column la stira sull'asse trasversale).
	local toolbar = ui.row({
		height = TOOLBAR_H,
		align = "center",
		gap = 4,
		padding = 2,
		fill = "surface_container/0.95",
	}, {
		ui.label({ text = STR.title, fontWeight = "bold", color = "primary" }),
		ui.button({ text = noctalia.tr("editor.split_h"), controlSize = "sm", tooltip = STR.split_h_tooltip, onClick = function() splitFocused("h") end }),
		ui.button({ text = noctalia.tr("editor.split_v"), controlSize = "sm", tooltip = STR.split_v_tooltip, onClick = function() splitFocused("v") end }),
		ui.button({ text = "−", controlSize = "sm", tooltip = noctalia.tr("editor.divider_left_tooltip"), onClick = function() moveDivider(-0.02) end }),
		ui.button({ text = "+", controlSize = "sm", tooltip = noctalia.tr("editor.divider_right_tooltip"), onClick = function() moveDivider(0.02) end }),
		ui.slider({
			min = 0.05,
			max = 0.95,
			step = 0.01,
			value = splitRatio,
			enabled = splitPair ~= nil,
			controlSize = "sm",
			width = 90,
			onChange = function(v) moveDivider((tonumber(v) or 0.5) - splitRatio) end,
		}),
		-- Toggle unità di misura per le dimensioni della zona focus.
		-- BUGFIX: selectedIndex è 0-BASED (verificato nel repo ufficiale:
		-- `aspectRatioIndex = 0` = prima opzione, accesso `options[idx + 1]`).
		-- Prima era `(unitMode == "px") and 2 or 1`: con unitMode="pct"
		-- passava 1 → selezionava "px" (seconda opzione) mentre i valori erano
		-- in %. Ora: 0 = "%", 1 = "px", coerente con unitMode.
		ui.segmented({
			options = { STR.unit_pct, STR.unit_px },
			selectedIndex = (unitMode == "px") and 1 or 0,
			height = 32,
			tooltip = STR.unit_tooltip,
			onChange = function(index, value)
				-- Firma: (indice, valore), entrambi stringhe. L'indice è la
				-- fonte primaria (0 = "%", 1 = "px"); il valore è un fallback
				-- difensivo nel caso la firma cambi.
				local idx = tonumber(index)
				if idx ~= nil then
					unitMode = (idx >= 1) and "px" or "pct"
				else
					unitMode = (value == STR.unit_px) and "px" or "pct"
				end
				-- Ricrea i campi dimensione con i valori nella nuova unità.
				dimWText = nil
				dimHText = nil
				inputKey = inputKey + 1
				render()
			end,
		}),
		-- Campi dimensione (Larghezza × Altezza) della zona focus: i
		-- placeholder fungono da etichetta (niente label verbose, per
		-- risparmiare larghezza). value = testo iniziale: i campi vengono
		-- ricreati (key legata a inputKey+unità) con i valori aggiornati.
		ui.input({
			key = "dimw-" .. inputKey .. "-" .. unitMode,
			value = focused and zoneDimInUnit(focused, "w") or "",
			placeholder = STR.width_ph,
			width = 72,
			controlSize = "sm",
			submitOnEnter = true,
			tooltip = STR.width_ph,
			onChange = function(text) dimWText = text end,
			onSubmit = function(text)
				dimWText = text
				applyStoredDims()
			end,
		}),
		ui.input({
			key = "dimh-" .. inputKey .. "-" .. unitMode,
			value = focused and zoneDimInUnit(focused, "h") or "",
			placeholder = STR.height_ph,
			width = 72,
			controlSize = "sm",
			submitOnEnter = true,
			tooltip = STR.height_ph,
			onChange = function(text) dimHText = text end,
			onSubmit = function(text)
				dimHText = text
				applyStoredDims()
			end,
		}),
		ui.button({ text = STR.apply, controlSize = "sm", tooltip = STR.apply_tooltip, onClick = function() applyStoredDims() end }),
		ui.button({ text = noctalia.tr("editor.merge"), controlSize = "sm", tooltip = STR.merge_tooltip, onClick = function() mergeFocused() end }),
		ui.button({ text = noctalia.tr("editor.delete"), controlSize = "sm", variant = "destructive", tooltip = STR.delete_tooltip, onClick = function() deleteFocused() end }),
		ui.button({ text = noctalia.tr("editor.save"), controlSize = "sm", variant = "primary", tooltip = STR.save_tooltip, onClick = function() save() end }),
		ui.button({ text = noctalia.tr("editor.cancel"), controlSize = "sm", variant = "ghost", tooltip = STR.cancel_tooltip, onClick = function() cancel() end }),
		-- Issue 3: campo nome del layout (mancava): a destra di "Annulla".
		-- onChange aggiorna layoutName usato da save()/buildLayout(). La key
		-- segue inputKey così il campo viene ricreato con il nome del layout
		-- aperto (openEditor incrementa inputKey).
		ui.input({
			key = "layoutname-" .. inputKey,
			value = layoutName,
			placeholder = STR.layout_name_ph,
			width = 150,
			controlSize = "sm",
			tooltip = STR.layout_name_tooltip,
			onChange = function(text) layoutName = text end,
		}),
	})

	-- Zone: ogni zona è un ui.column con size esplicita e translate che
	-- compensa la posizione di flow dentro l'area sotto la toolbar.
	local zoneChildren = {}
	local flowY = 0
	for i, z in ipairs(zones) do
		local zx = (tonumber(z.x) or 0) * ow
		local zy = (tonumber(z.y) or 0) * areaH
		local zw = (tonumber(z.w) or 0) * ow
		local zh = (tonumber(z.h) or 0) * areaH
		if zw > 0 and zh > 0 then
			local isFocused = (i == focusedIndex)
			local isHovered = (hoveredZoneId == tostring(z.id or i))
			-- fill: zona focus più intensa (alpha 0.45), hover 0.30, altre 0.18
			local alpha = isFocused and 0.45 or (isHovered and 0.30 or 0.18)
			local a = math.clamp(math.floor(alpha * 255 + 0.5), 0, 255)
			local fillHex = (type(primary) == "string" and #primary >= 7) and (primary .. string.format("%02x", a)) or "#4f9dde"
			-- border: focus=3, hover=2 (FancyZones "il mouse ingrossa la linea"), altre=1
			local bw = isFocused and 3 or (isHovered and 2 or 1)
			local box = ui.column({
				key = "zone-" .. tostring(z.id or i),
				width = zw,
				height = zh,
			translateX = zx,
			translateY = zy - flowY,
			fill = fillHex,
				border = primary,
				borderWidth = bw,
				align = "center",
				justify = "center",
				onClick = function() focusZone(i) end,
				-- Hover FancyZones: il puntatore "ingrossa" la zona/bordo.
				-- Guard: render() solo allo stato change (no loop; il nodo ha
				-- key stabile, Noctalia lo aggiorna in-place senza distruggerlo).
				onHover = function(state)
					local id = tostring(z.id or i)
					local newHover = (state == "true") and id or nil
					if hoveredZoneId ~= newHover then
						hoveredZoneId = newHover
						render()
					end
				end,
			}, {
				ui.label({
					text = tostring(z.name or z.id or ""),
					color = "on_surface",
					fontWeight = isFocused and "bold" or "normal",
				}),
				-- Display in tempo reale delle dimensioni in px della zona:
				-- ricalcolato a ogni render (ogni drag del divisore o modifica
				-- passa da render()), quindi si aggiorna mentre si trascina.
				ui.label({
					text = zoneDimInUnit(z, "w") .. "×" .. zoneDimInUnit(z, "h") .. (unitMode == "px" and STR.px_suffix or "%"),
					color = "on_surface_variant",
					fontSize = 12,
				}),
				-- Delete col mouse: ui.button è l'unico controllo con onClick
				-- affidabile e gestisce anche il right-click (onRightClick),
				-- che le zone come ui.column non hanno (doc declarative-ui:
				-- onRightClick esiste solo su ui.button). Il pulsante "×"
				-- elimina questa zona con reflow (niente buchi).
				ui.button({
					text = "×",
					controlSize = "sm",
					variant = "ghost",
					tooltip = STR.zone_delete_tooltip,
					onClick = function() deleteZoneAt(i) end,
				}),
			})
			table.insert(zoneChildren, box)
		end
		flowY = flowY + zh
	end

	-- Overlay mouse (stile FancyZones): una linea segue il puntatore e il
	-- click taglia alla posizione cliccata. La superficie input è un
	-- ui.pixelStream (unico controllo Noctalia 5.8.0 con coordinate del
	-- puntatore: onPointerMove/Down/Up/RightClick, doc declarative-ui):
	-- il daemon fa da companion (frame trasparenti, vedi daemon/companion.rs)
	-- quindi il controllo è invisibile ma attivo. Le callback sono closure
	-- STABILI (create una volta sola): se cambiassero a ogni render,
	-- Noctalia cancellerebbe il drag in corso (onPointerCancel).
	if mousePos then
		local lx = mousePos.x * ow
		local ly = mousePos.y * areaH
		if splitAxis == "h" then
			-- Linea verticale: il click splitterà in due metà sinistra/destra.
			table.insert(zoneChildren, ui.column({
				key = "mouse-line",
				width = 2,
				height = areaH,
				translateX = lx - 1,
				translateY = -flowY,
				fill = primary,
			}))
			flowY = flowY + areaH
		else
			-- Linea orizzontale (after right-click): split alto/basso.
			table.insert(zoneChildren, ui.column({
				key = "mouse-line",
				width = ow,
				height = 2,
				translateX = 0,
				translateY = -flowY + ly - 1,
				fill = primary,
			}))
			flowY = flowY + 2
		end
	end
	-- Issue 4: evidenziazione del divisore in hover — quando il puntatore
	-- (pixelStream) è vicino al divisore attivo, questo viene disegnato
	-- spesso (4 px) e lampeggiante (opacity alternata da update()) per
	-- indicare che tenendo premuto si trascina.
	if dividerHovered and splitPair then
		if splitPair.axis == "h" then
			local divX = (splitPair.boxX + splitPair.boxW * splitRatio) * ow
			table.insert(zoneChildren, ui.column({
				key = "divider-hl",
				width = 4,
				height = areaH,
				translateX = divX - 2,
				translateY = -flowY,
				fill = primary,
				opacity = blinkOn and 1.0 or 0.35,
			}))
			flowY = flowY + areaH
		else
			local divY = (splitPair.boxY + splitPair.boxH * splitRatio) * areaH
			table.insert(zoneChildren, ui.column({
				key = "divider-hl",
				width = ow,
				height = 4,
				translateX = 0,
				translateY = -flowY + divY - 2,
				fill = primary,
				opacity = blinkOn and 1.0 or 0.35,
			}))
			flowY = flowY + 4
		end
	end
	if companionSocket then
		table.insert(zoneChildren, ui.pixelStream({
			key = "mouse-surface",
			path = companionSocket,
			width = ow,
			height = areaH,
			-- Issue 3 (drift orizzontale): con fit="contain" (default) il
			-- frame 640×360 viene letterboxato dentro il nodo e le
			-- coordinate del puntatore sono relative al frame visualizzato
			-- (imagePosition in pixel_stream_view.cpp: x = (localX - offset)
			-- / imageWidth). Su ultrawide l'immagine occupava solo la parte
			-- centrale → la linea non seguiva il puntatore verso i lati.
			-- Con fit="stretch" il frame riempie tutto il nodo e x/y 0..1
			-- corrispondono linearmente a 0..larghezza/altezza del layer.
			-- I pixel sono trasparenti, la distorsione non si vede.
			fit = "stretch",
			translateY = -flowY,
			onPointerMove = _fzPointerMove,
			onPointerDown = _fzPointerDown,
			onPointerUp = _fzPointerUp,
			onPointerCancel = _fzPointerCancel,
			onRightClick = _fzPointerRightClick,
			-- Issue 2 + 5: tastiera. Dichiarando onTextInput/onKeyEvent il
			-- pixelStream diventa focusabile col click e riceve i tasti:
			-- Esc (chord "Escape") e i modificatori (chord "Ctrl+Control_L"
			-- ecc.) arrivano SOLO qui, non a ui.input (che scarta i tasti
			-- non-stampabili) e non ai pointer event (senza modificatori).
			onTextInput = _fzTextInput,
			onKeyEvent = _fzKeyEvent,
		}))
		flowY = flowY + areaH
	end

	local zonesContainer = ui.column({ flexGrow = 1, align = "start" }, zoneChildren)
	-- Key sink tastiera (Issue 1: era dentro la toolbar e causava il
	-- troncamento a destra dopo "Cancel"). Ora è un nodo nascosto 1×1 fuori
	-- dalla riga: key FISSA (non ricreato) così focus=true lo attiva una
	-- sola volta alla creazione senza rubare il focus al pixelStream dopo
	-- il primo click. frameVisible=false: nessun frame visibile.
	local keySink = ui.input({
		key = "keysink",
		focus = true,
		frameVisible = false,
		width = 1,
		height = 1,
		placeholder = "",
		onChange = function(text) onKeyChar(text) end,
	})
	-- Toolbar come PRIMO figlio: flow y=0 (posizione naturale in alto).
	-- Le zone usano translateY = zy - flowY per posizionarsi da y=0.
	layer.render(ui.column({ align = "start" }, { toolbar, zonesContainer, keySink }))
end

-- ---------------------------------------------------------------------------
-- Lifecycle
-- ---------------------------------------------------------------------------

-- Forward: definita sotto (serve anche al fallback status, che gira dopo).
local applyUsableAreaMargins

--- Fallback: se il payload editor.open non contiene usableArea, la
--- richiediamo con `status` (che la espone in outputs[].usableArea) e la
--- memorizziamo. Non bloccante: nel frattempo usableW/usableH ripiegano
--- sulla dimensione logica dell'output. Al primo fallimento avvisiamo
--- l'utente (una sola volta per sessione dell'entry).
local function notifyNoUsableArea()
	if not warnedNoUsableArea then
		warnedNoUsableArea = true
		noctalia.notify("Umbriel FancyZones", STR.no_usable_area)
	end
end

local function requestUsableAreaFromStatus()
	Transport.request("status", { json = true }, function(resp)
		local ok = type(resp) == "table" and resp.ok or nil
		if type(ok) ~= "table" or type(ok.outputs) ~= "table" then
			notifyNoUsableArea()
			return
		end
		-- Output di riferimento: quello focusato, altrimenti il primo.
		local target
		for _, o in ipairs(ok.outputs) do
			if o.focused then
				target = o
				break
			end
		end
		target = target or ok.outputs[1]
		local ua = type(target) == "table" and target.usableArea or nil
		if type(ua) == "table" and (tonumber(ua.w) or 0) > 0 and (tonumber(ua.h) or 0) > 0 then
			usableArea = {
				x = tonumber(ua.x) or 0,
				y = tonumber(ua.y) or 0,
				w = tonumber(ua.w),
				h = tonumber(ua.h),
			}
			applyUsableAreaMargins(usableArea)
			render()
		else
			notifyNoUsableArea()
		end
	end)
end

--- Toolbar a +0+0 (richiesta utente): la layer editor è full-screen
--- (margins = 0 su tutti i lati), quindi la toolbar — primo figlio in flow —
--- sta nell'angolo in alto a sinistra dello schermo, SOPRA la barra
--- Noctalia. Le zone restano mappate sulla usable area (usableW/usableH)
--- e partono sotto la toolbar. La funzione resta chiamata con la usable
--- area dal payload/status, ma i margins sono fissi a 0.
applyUsableAreaMargins = function(ua)
	if type(ua) ~= "table" then
		return
	end
	noctalia.layer.configure("editor", {
		margins = {
			top = 0,
			bottom = 0,
			left = 0,
			right = 0,
		},
	})
end

local function openEditor(payload)
	layoutId = payload.layoutId
	layoutName = payload.layoutName or noctalia.tr("editor.layout_custom_of", { id = tostring(payload.layoutId or "canvas") })
	zones = {}
	zoneCounter = 0
	splitPair = nil
	splitRatio = 0.5
	focusedIndex = 1
	-- Reset stato mouse: la linea riparte pulita a ogni apertura.
	mousePos = nil
	splitAxis = "h"
	dragState = nil
	-- Socket del companion pixel-stream (daemon ≥ questa versione): il
	-- payload editor.open lo include; con daemon vecchio è assente → niente
	-- superficie mouse (fallback: click sulle zone).
	companionSocket = (type(payload.companionSocket) == "string" and payload.companionSocket ~= "") and payload.companionSocket or nil
	-- Usable area per la conversione px↔frazione: il daemon la include nel
	-- payload editor.open (campo usableArea). Se assente (daemon vecchio),
	-- la richiediamo con `status` e la ripieghiamo sulla dimensione logica
	-- dell'output (vedi usableW/usableH).
	if type(payload.usableArea) == "table" then
		usableArea = {
			x = tonumber(payload.usableArea.x) or 0,
			y = tonumber(payload.usableArea.y) or 0,
			w = tonumber(payload.usableArea.w) or 0,
			h = tonumber(payload.usableArea.h) or 0,
		}
		applyUsableAreaMargins(usableArea)
	else
		usableArea = nil
		requestUsableAreaFromStatus()
	end
	if type(payload.zones) == "table" and #payload.zones > 0 then
		for i, z in ipairs(payload.zones) do
			table.insert(zones, {
				id = tostring(z.id or nextZoneId()),
				name = z.name,
				x = tonumber(z.x) or 0,
				y = tonumber(z.y) or 0,
				w = tonumber(z.w) or 1,
				h = tonumber(z.h) or 1,
			})
		end
	else
		-- Partenza da una zona full-screen.
		table.insert(zones, { id = nextZoneId(), name = noctalia.tr("editor.zone_name", { index = 1 }), x = 0, y = 0, w = 1, h = 1 })
	end
	inputKey = inputKey + 1
	render()
end

do
	local initial = noctalia.state.get("editor.open")
	if type(initial) == "table" then
		openEditor(initial)
	end
end

noctalia.state.watch("editor.open", function(payload)
	if type(payload) == "table" then
		openEditor(payload)
	end
end)

-- Il transport dell'editor polla le risposte (es. editor.save).
Transport.start(100)
function update()
	Transport.onUpdate()
	-- Issue 4: lampeggio del divisore in hover. update() gira ogni ~100 ms
	-- (noctalia.setUpdateInterval): ogni 4 tick (~400 ms) alterna blinkOn e
	-- ridisegna, ma solo se un divisore è in hover (niente re-render inutili).
	if dividerHovered then
		blinkCounter = blinkCounter + 1
		if blinkCounter >= 4 then
			blinkCounter = 0
			blinkOn = not blinkOn
			render()
		end
	end
end

noctalia.log("editor: entry caricata (lazy, in attesa di editor.open)")
