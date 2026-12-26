// World view of the Projects tab, an experiment. Each project is a building on a fixed plot
// on one of two islands, so a project's place never changes (a memory palace). The plots,
// islands, landmarks and the path come from queue.json ("projectWorld", read from
// world.toml); rank, column, level and jobs come from "projectBoard". Nothing about the
// projects is written in this file.
//
// Drawn with plain QML items in an isometric layout, stacked by plot position. The camera is
// fixed in direction: drag to pan, wheel to zoom. There are no timers and no animations, and
// the scene is rebuilt only when the data it draws changes, so it costs nothing while idle.
// main.qml loads this file in a Loader and sets `host` to its root.

import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import org.kde.plasma.components as PlasmaComponents
import org.kde.kirigami as Kirigami

Item {
    id: world
    property var host: null

    // i18n comes from the Plasma engine; a plain test harness has none.
    function tr(text, a, b) {
        if (typeof i18n === "function")
            return b !== undefined ? i18n(text, a, b) : a !== undefined ? i18n(text, a) : i18n(text);
        return text.replace("%1", a).replace("%2", b);
    }

    // ---- Data ----------------------------------------------------------------------------

    readonly property var localQ: host ? host.localQ : ({})
    readonly property var map: localQ.projectWorld || ({})
    // Without the personal projects while the panel hides them; their plots then look free.
    readonly property var board: Object.assign({}, localQ.projectBoard || {}, host && host.shownProjects ? {projects: host.shownProjects} : {})
    // Only what the scene draws. The file is rewritten every 5 s; the scene is rebuilt only
    // when this text changes.
    readonly property string dataKey: JSON.stringify([map, (board.projects || []).map(p => [p.id, p.name, p.kind, p.column, p.ranked, p.rank, p.levels, p.jobsBy]), board.unsorted || {}, board.machines || [], here, host ? host.themed : false, host ? host.pt : {}])
    onDataKeyChanged: Qt.callLater(rebuild)
    Component.onCompleted: rebuild()

    property var plots: []        // plots in path order, each with its project (or none)
    property var dock: []         // projects with no plot
    property var islands: []
    property var landmarks: []
    property var pathParts: []
    property var top3: []
    property var machines: []
    property var unsorted: ({})
    property var bounds: ({ x: 0, y: 0, w: 1, h: 1 })
    property string selectedId: ""

    // ---- Colours, from the panel palette ---------------------------------------------------

    readonly property bool themed: host ? host.themed : false
    readonly property var pt: host ? host.pt : ({})
    function mut(c) {
        return host ? host.muted(c) : c;
    }
    function mix(a, b, amount) {
        return Kirigami.ColorUtils.tintWithAlpha(a, b, amount);
    }
    readonly property color ink: Kirigami.Theme.textColor
    readonly property color windowColor: themed ? pt.window : mix(Kirigami.Theme.backgroundColor, "black", 0.18)
    readonly property color cardColor: themed ? pt.card : mix(windowColor, ink, 0.045)
    // Water is blue in every theme; the theme's own colours are used for the rest.
    readonly property color water: mix(windowColor, "#3f7fbf", 0.3)
    readonly property color waterLine: mix(water, ink, 0.08)
    readonly property color land: mix(mix(cardColor, mut(Kirigami.Theme.positiveTextColor), 0.2), ink, 0.04)
    readonly property color cliff: Qt.darker(land, 1.45)
    readonly property color pathColour: mix(land, ink, 0.2)
    readonly property color yardColour: mix(land, ink, 0.09)
    readonly property color wood: mix(mix(land, "#8a6a42", 0.7), ink, 0.05)
    readonly property color gold: mix(mut(Kirigami.Theme.neutralTextColor), "#f2c94c", 0.55)
    readonly property color grey: mix(windowColor, ink, 0.42)
    readonly property color dark: mix(windowColor, "black", 0.35)
    readonly property color red: mut(Kirigami.Theme.negativeTextColor)
    readonly property color okColour: mut(Kirigami.Theme.positiveTextColor)
    readonly property color accent: themed ? pt.accent : Kirigami.Theme.highlightColor
    readonly property color waitColour: mut(Kirigami.Theme.neutralTextColor)
    readonly property var machinePalette: [mut(Kirigami.Theme.linkColor), themed ? pt.extra : mut(Kirigami.Theme.highlightColor), okColour, waitColour]
    function machineColour(name) {
        const i = machines.indexOf(name);
        return machinePalette[(i < 0 ? machines.length : i) % machinePalette.length];
    }
    function machineLetter(name) {
        return String(name || "?").charAt(0).toUpperCase();
    }

    readonly property real fs: host ? host.fs : 10
    readonly property real fsSmall: host ? host.fsSmall : 9
    readonly property real gu: Kirigami.Units.gridUnit

    // ---- Isometric geometry ----------------------------------------------------------------

    // One tile is 64 x 32 scene units. Tile x runs to the lower right, tile y to the lower left.
    function sx(x, y) {
        return (x - y) * 32;
    }
    function sy(x, y) {
        return (x + y) * 16;
    }
    // A point dx, dy tiles from an anchor, z units above the ground, in the anchor's frame.
    function iso(dx, dy, z) {
        return Qt.point((dx - dy) * 32, (dx + dy) * 16 - (z || 0));
    }
    function poly(pts, fill, edge) {
        return {
            pts: pts.concat([pts[0]]),
            fill: fill,
            stroke: edge === undefined ? Qt.darker(fill, 1.5) : edge,
            width: 0.8
        };
    }
    function line(pts, colour, width) {
        return {
            pts: pts,
            fill: "transparent",
            stroke: colour,
            width: width
        };
    }
    function ground(x0, y0, x1, y1, fill) {
        return poly([iso(x0, y0), iso(x1, y0), iso(x1, y1), iso(x0, y1)], fill, "transparent");
    }
    // A box: its two front walls and its top.
    function box(out, ax, ay, z0, h, wall, top, cx, cy) {
        const ox = cx || 0, oy = cy || 0;
        out.push(poly([iso(ox + ax, oy - ay, z0), iso(ox + ax, oy + ay, z0), iso(ox + ax, oy + ay, z0 + h), iso(ox + ax, oy - ay, z0 + h)], Qt.darker(wall, 1.3)));
        out.push(poly([iso(ox - ax, oy + ay, z0), iso(ox + ax, oy + ay, z0), iso(ox + ax, oy + ay, z0 + h), iso(ox - ax, oy + ay, z0 + h)], wall));
        if (top)
            out.push(poly([iso(ox - ax, oy - ay, z0 + h), iso(ox + ax, oy - ay, z0 + h), iso(ox + ax, oy + ay, z0 + h), iso(ox - ax, oy + ay, z0 + h)], top));
    }
    // Windows on both front walls: lit or dark.
    function windows(out, ax, ay, z0, h, n, glow) {
        for (let i = 0; i < n; i++) {
            const a = -ax + (2 * ax) * (i + 0.28) / n, b = a + (2 * ax) * 0.44 / n;
            out.push(poly([iso(a, ay, z0 + h * 0.38), iso(b, ay, z0 + h * 0.38), iso(b, ay, z0 + h * 0.72), iso(a, ay, z0 + h * 0.72)], glow, "transparent"));
            const c = -ay + (2 * ay) * (i + 0.28) / n, d = c + (2 * ay) * 0.44 / n;
            out.push(poly([iso(ax, c, z0 + h * 0.38), iso(ax, d, z0 + h * 0.38), iso(ax, d, z0 + h * 0.72), iso(ax, c, z0 + h * 0.72)], Qt.darker(glow, 1.15), "transparent"));
        }
    }
    // A roof ridge along x.
    function gable(out, ax, ay, h, r, wall, roof) {
        out.push(poly([iso(-ax, -ay, h), iso(ax, -ay, h), iso(ax, 0, h + r), iso(-ax, 0, h + r)], Qt.darker(roof, 1.15)));
        out.push(poly([iso(ax, -ay, h), iso(ax, ay, h), iso(ax, 0, h + r)], Qt.darker(wall, 1.3)));
        out.push(poly([iso(-ax, ay, h), iso(ax, ay, h), iso(ax, 0, h + r), iso(-ax, 0, h + r)], roof));
    }
    function pyramid(out, a, h, r, roof) {
        const t = iso(0, 0, h + r);
        out.push(poly([iso(-a, -a, h), iso(a, -a, h), t], Qt.darker(roof, 1.25)));
        out.push(poly([iso(-a, -a, h), iso(-a, a, h), t], Qt.darker(roof, 1.1)));
        out.push(poly([iso(a, -a, h), iso(a, a, h), t], Qt.darker(roof, 1.3)));
        out.push(poly([iso(-a, a, h), iso(a, a, h), t], roof));
    }
    function ellipse(cx, cy, rx, ry, from, to, n) {
        const pts = [];
        for (let i = 0; i <= n; i++) {
            const t = from + (to - from) * i / n;
            pts.push(Qt.point(cx + rx * Math.cos(t), cy - ry * Math.sin(t)));
        }
        return pts;
    }

    // How high a name sits above the ground: near the roof, but held between 44 and 56 so the
    // names along a street keep the street's spacing and never cover each other.
    function labelHeight(shape) {
        return Math.max(44, Math.min(56, shapeTop[shape]));
    }

    // Height of each shape's highest point, for its hover area.
    readonly property var shapeTop: ({
            tower: 66,
            hall: 30,
            dome: 42,
            greenhouse: 28,
            workshop: 32,
            mill: 52,
            lab: 46,
            house: 34
        })

    // The look of one building. `s` is the plot's state: shape, colour, column, roof, glow.
    function buildingParts(s) {
        const out = [], c = s.colour, roof = s.roof, glow = s.glow;
        // An idea keeps its own shape, muted and dark, with a scaffold around it.
        const idea = s.column === "idea";
        const wall = idea ? mix(c, windowColor, 0.55) : c;
        // Foundation slab, the same for every shape.
        box(out, 0.78, 0.66, 0, 3, grey, mix(grey, ink, 0.1));
        switch (s.shape) {
        case "tower":
            box(out, 0.42, 0.42, 3, 40, wall, null);
            windows(out, 0.42, 0.42, 3, 18, 1, glow);
            windows(out, 0.42, 0.42, 21, 18, 1, glow);
            pyramid(out, 0.5, 43, 20, roof);
            break;
        case "hall":
            box(out, 0.72, 0.5, 3, 16, wall, null);
            windows(out, 0.72, 0.5, 3, 16, 3, glow);
            gable(out, 0.78, 0.56, 19, 11, wall, roof);
            break;
        case "dome":
            box(out, 0.6, 0.6, 3, 12, wall, roof);
            windows(out, 0.6, 0.6, 3, 12, 2, glow);
            out.push(poly(ellipse(0, -15, 34, 26, 0, Math.PI, 14), roof));
            out.push(poly(ellipse(-8, -27, 8, 6, 0, 2 * Math.PI, 10), Qt.lighter(roof, 1.25), "transparent"));
            out.push(line([Qt.point(0, -41), Qt.point(0, -48)], Qt.darker(roof, 1.6), 1.5));
            break;
        case "greenhouse":
            {
                const glass = Qt.rgba(mix(wall, "white", 0.55).r, mix(wall, "white", 0.55).g, mix(wall, "white", 0.55).b, 0.6);
                box(out, 0.72, 0.48, 3, 12, glass, null);
                const pane = mix(glass, roof, 0.6);
                gable(out, 0.72, 0.48, 15, 12, glass, Qt.rgba(pane.r, pane.g, pane.b, 0.75));
                for (let i = 0; i <= 4; i++) {
                    const a = -0.72 + 1.44 * i / 4;
                    out.push(line([iso(a, 0.48, 3), iso(a, 0.48, 15), iso(a, 0, 27)], c, 1.2));
                }
                out.push(line([iso(-0.72, 0, 27), iso(0.72, 0, 27)], c, 1.6));
                out.push(line([iso(0.72, -0.48, 3), iso(0.72, -0.48, 15)], c, 1.2));
                if (s.lit)
                    out.push(poly([iso(-0.5, 0.48, 6), iso(0.5, 0.48, 6), iso(0.5, 0.48, 11), iso(-0.5, 0.48, 11)], Qt.rgba(glow.r, glow.g, glow.b, 0.55), "transparent"));
                break;
            }
        case "workshop":
            // A sawtooth roof: three teeth with their glass sides facing +x.
            box(out, 0.72, 0.56, 3, 18, wall, roof);
            windows(out, 0.72, 0.56, 3, 18, 2, glow);
            for (let i = 0; i < 3; i++) {
                const a = -0.72 + 0.48 * i, b = a + 0.48, ay = 0.56, h = 21, t = 10;
                out.push(poly([iso(a, -ay, h), iso(a, ay, h), iso(b, ay, h + t), iso(b, -ay, h + t)], roof));
                out.push(poly([iso(b, -ay, h), iso(b, ay, h), iso(b, ay, h + t), iso(b, -ay, h + t)], s.lit ? glow : dark));
                out.push(poly([iso(a, ay, h), iso(b, ay, h), iso(b, ay, h + t)], Qt.darker(wall, 1.05)));
            }
            break;
        case "mill":
            // A slim tower with four sails that reach past its walls.
            box(out, 0.36, 0.36, 3, 34, wall, null);
            windows(out, 0.36, 0.36, 3, 14, 1, glow);
            pyramid(out, 0.44, 37, 13, roof);
            {
                const hub = iso(0.1, 0.4, 34), arm = 30, sail = mix(cardColor, "white", 0.55);
                for (const ang of [0.35, 1.92, 3.49, 5.06]) {
                    const ux = Math.cos(ang), uy = -Math.sin(ang), nx = -uy, ny = ux;
                    const at = (d, w) => Qt.point(hub.x + ux * d + nx * w, hub.y + uy * d + ny * w);
                    out.push(poly([at(7, 0), at(arm, 0), at(arm, 6), at(9, 4)], sail, mix(wood, ink, 0.3)));
                    out.push(line([hub, at(arm, 0)], mix(wood, ink, 0.3), 1.8));
                }
                out.push(poly(ellipse(hub.x, hub.y, 2.5, 2.5, 0, 2 * Math.PI, 8), mix(wood, ink, 0.3)));
            }
            break;
        case "lab":
            box(out, 0.6, 0.6, 3, 22, wall, roof);
            windows(out, 0.6, 0.6, 3, 22, 2, glow);
            box(out, 0.22, 0.22, 25, 8, mix(wall, "white", 0.2), mix(roof, "white", 0.1), -0.2, -0.2);
            out.push(line([iso(0.3, -0.3, 25), iso(0.3, -0.3, 44)], mix(ink, windowColor, 0.3), 1.4));
            out.push(poly(ellipse(iso(0.3, -0.3, 44).x, iso(0.3, -0.3, 44).y, 3, 3, 0, 2 * Math.PI, 8), s.lit ? glow : grey, "transparent"));
            break;
        default:
            // house
            box(out, 0.5, 0.5, 3, 16, wall, null);
            windows(out, 0.5, 0.5, 3, 16, 1, glow);
            gable(out, 0.58, 0.58, 19, 14, wall, roof);
            box(out, 0.07, 0.07, 26, 8, grey, mix(grey, ink, 0.2), 0.3, -0.25);
        }
        if (idea) {
            const h = Math.min(shapeTop[s.shape] - 6, 40), a = 0.74, sc = mix(wood, ink, 0.35);
            for (const [dx, dy] of [[-a, -a], [a, -a], [-a, a], [a, a]])
                out.push(line([iso(dx, dy, 3), iso(dx, dy, h)], sc, 1.6));
            for (const z of [h * 0.5, h])
                out.push(line([iso(-a, a, z), iso(a, a, z), iso(a, -a, z)], sc, 1.3));
            out.push(line([iso(-a, a, 3), iso(a, a, h * 0.5)], sc, 0.9));
            out.push(line([iso(a, a, 3), iso(a, -a, h * 0.5)], sc, 0.9));
        }
        if (s.column === "done") {
            const t = shapeTop[s.shape] - 2;
            out.push(line([iso(0, 0, t), iso(0, 0, t + 24)], mix(ink, windowColor, 0.2), 1.6));
            out.push(poly([iso(0, 0, t + 24), iso(0.5, -0.5, t + 19), iso(0, 0, t + 13)], okColour));
        }
        return out;
    }

    // The yard in front of a building, its gate and, for a blocked project, the barrier.
    function yardParts(s) {
        const out = [ground(-0.8, 0.82, 0.8, 1.6, yardColour)];
        const post = mix(wood, ink, 0.2);
        out.push(line([iso(-0.62, 1.68, 0), iso(-0.62, 1.68, 9)], post, 2));
        out.push(line([iso(0.62, 1.68, 0), iso(0.62, 1.68, 9)], post, 2));
        if (s.column === "blocked") {
            out.push(poly([iso(-0.62, 1.68, 5), iso(0.62, 1.68, 5), iso(0.62, 1.68, 10), iso(-0.62, 1.68, 10)], red, Qt.darker(red, 1.6)));
            for (let i = 0; i < 3; i++) {
                const a = -0.5 + 0.4 * i;
                out.push(poly([iso(a, 1.68, 5), iso(a + 0.16, 1.68, 5), iso(a + 0.24, 1.68, 10), iso(a + 0.08, 1.68, 10)], mix(red, "white", 0.85), "transparent"));
            }
        }
        return out;
    }

    // A landmark needs a finite position; a bridge also needs a far end that differs from it.
    function landmarkOk(m) {
        const fin = v => typeof v === "number" && isFinite(v);
        if (!m || !fin(m.x) || !fin(m.y))
            return false;
        return m.kind !== "bridge" || (fin(m.x2) && fin(m.y2) && (m.x2 !== m.x || m.y2 !== m.y));
    }

    function landmarkParts(m) {
        const out = [];
        switch (m.kind) {
        case "harbour":
            // A pier out into the water toward -x, and a sail boat beside it.
            out.push(ground(-1.6, -0.45, 1.2, 0.45, wood));
            for (let i = -1; i <= 1; i++)
                out.push(line([iso(i * 0.9, -0.45, 0), iso(i * 0.9, 0.45, 0)], Qt.darker(wood, 1.3), 0.8));
            out.push(poly([iso(-1.6, -1.6, 0), iso(-0.6, -1.6, 0), iso(-0.4, -1.25, 0), iso(-0.6, -0.9, 0), iso(-1.6, -0.9, 0)], mix(wood, ink, 0.12)));
            out.push(line([iso(-1.1, -1.25, 0), iso(-1.1, -1.25, 28)], mix(ink, windowColor, 0.3), 1.4));
            out.push(poly([iso(-1.1, -1.25, 28), iso(-1.1, -1.25, 6), iso(-0.4, -1.25, 6)], mix(cardColor, "white", 0.6)));
            break;
        case "dock":
            // A jetty where projects with no plot wait.
            out.push(ground(-1.4, -0.4, 1.6, 0.4, wood));
            for (let i = 0; i < 4; i++)
                out.push(line([iso(-1.4 + 0.75 * i, -0.4, 0), iso(-1.4 + 0.75 * i, 0.4, 0)], Qt.darker(wood, 1.3), 0.8));
            break;
        case "bridge":
            {
                // Deck, then the two rails.
                const c = strip([0, 0], [m.x2 - m.x, m.y2 - m.y], 0.38).map(([x, y]) => iso(x, y, 3));
                const rail = (a, b) => line([a, Qt.point(a.x, a.y - 8), Qt.point(b.x, b.y - 8), b], Qt.darker(wood, 1.5), 1.5);
                out.push(poly(c, wood));
                out.push(rail(c[0], c[1]));
                out.push(rail(c[3], c[2]));
                break;
            }
        case "hill":
            // A green mound with a few trees.
            out.push(poly(ellipse(0, 6, 70, 40, 0, Math.PI, 18), mix(land, okColour, 0.22), "transparent"));
            out.push(poly(ellipse(-12, 6, 40, 26, 0, Math.PI, 12), mix(land, okColour, 0.32), "transparent"));
            for (const [tx, ty] of [[-30, -6], [8, -22], [34, -4], [-6, -30]]) {
                out.push(line([Qt.point(tx, ty), Qt.point(tx, ty - 8)], wood, 2));
                out.push(poly(ellipse(tx, ty - 12, 7, 8, 0, 2 * Math.PI, 10), Qt.darker(mix(land, okColour, 0.45), 1.25)));
            }
            break;
        case "lighthouse":
            box(out, 0.3, 0.3, 0, 8, grey, null);
            for (let i = 0; i < 4; i++)
                box(out, 0.24, 0.24, 8 + 10 * i, 10, i % 2 ? red : mix(cardColor, "white", 0.7), null);
            box(out, 0.28, 0.28, 48, 7, gold, null);
            pyramid(out, 0.3, 55, 9, red);
            break;
        case "lostfound":
            box(out, 0.45, 0.45, 0, 13, mix(grey, wood, 0.4), null);
            out.push(poly([iso(-0.1, 0.45, 0), iso(0.25, 0.45, 0), iso(0.25, 0.45, 9), iso(-0.1, 0.45, 9)], dark));
            gable(out, 0.52, 0.52, 13, 9, mix(grey, wood, 0.4), mix(grey, ink, 0.1));
            break;
        }
        return out;
    }

    // A flat strip of half width w from tile a to tile b, at any angle: four tile corners.
    function strip(a, b, w) {
        const dx = b[0] - a[0], dy = b[1] - a[1], len = Math.hypot(dx, dy) || 1;
        const ux = dx / len * w, uy = dy / len * w, nx = -uy, ny = ux;
        return [[a[0] - ux + nx, a[1] - uy + ny], [b[0] + ux + nx, b[1] + uy + ny], [b[0] + ux - nx, b[1] + uy - ny], [a[0] - ux - nx, a[1] - uy - ny]];
    }

    // The path: one flat strip per segment.
    function pathStrip(pts) {
        const out = [];
        const toScreen = ([x, y]) => Qt.point(sx(x, y), sy(x, y));
        for (let i = 0; i + 1 < pts.length; i++)
            out.push(poly(strip(pts[i], pts[i + 1], 0.28).map(toScreen), pathColour, "transparent"));
        // A square at each bend fills the corner between two strips.
        for (const [x, y] of pts.slice(1, -1))
            out.push(poly([[x - 0.3, y - 0.3], [x + 0.3, y - 0.3], [x + 0.3, y + 0.3], [x - 0.3, y + 0.3]].map(toScreen), pathColour, "transparent"));
        return out;
    }

    // ---- Building the scene from the data ---------------------------------------------------

    readonly property var bandOrder: ["high", "normal", "low", "floor", "never"]
    // The level on the machine this panel runs on. Without one there, the best level anywhere.
    readonly property string here: (board.local || {}).machine || ""
    function band(p) {
        const own = (p.levels || {})[here];
        if (bandOrder.indexOf(own) >= 0)
            return own;
        const levels = Object.values(p.levels || {}).filter(l => bandOrder.indexOf(l) >= 0);
        if (!levels.length)
            return "normal";
        return levels.sort((a, b) => bandOrder.indexOf(a) - bandOrder.indexOf(b))[0];
    }
    function shortName(name) {
        return String(name || "").replace(/\s*\(.*\)\s*$/, "");
    }

    function rebuild() {
        const projects = board.projects || [];
        const byId = {};
        for (const p of projects)
            byId[p.id] = p;
        machines = board.machines || [];
        unsorted = board.unsorted || {};
        const placed = {};
        const out = [];
        for (const pl of map.plots || []) {
            const p = pl.project ? byId[pl.project] : undefined;
            if (p)
                placed[p.id] = true;
            const b = p ? band(p) : "normal";
            const column = p ? p.column : "idea";
            const lit = !!p && (column === "active" || column === "blocked") && b !== "floor" && b !== "never";
            const colour = pl.colour || "#888888";
            const s = {
                id: p ? p.id : "",
                p: p || null,
                x: pl.x,
                y: pl.y,
                order: pl.order,
                shape: pl.shape,
                colour: colour,
                column: column,
                free: !p,
                band: b,
                lit: lit,
                roof: b === "high" ? gold : b === "normal" ? mix(colour, "white", 0.25) : b === "low" ? grey : mix(grey, windowColor, 0.35),
                glow: !lit ? dark : b === "high" ? mix(gold, "white", 0.35) : b === "normal" ? mix(ink, gold, 0.25) : mix(grey, ink, 0.25)
            };
            s.parts = p ? buildingParts(s) : [ground(-0.7, -0.6, 0.7, 0.6, mix(land, ink, 0.07))];
            s.yard = p ? yardParts(s) : [];
            s.jobs = p ? jobGroups(p.jobsBy || {}) : ({
                    running: [],
                    waiting: []
                });
            out.push(s);
        }
        plots = out;
        dock = projects.filter(p => !placed[p.id]);
        islands = (map.islands || []).map(i => {
            const top = i.outline.map(([x, y]) => Qt.point(sx(x, y), sy(x, y)));
            return {
                id: i.id,
                cliff: poly(top.map(q => Qt.point(q.x, q.y + 10)), cliff, "transparent"),
                top: poly(top, land, Qt.darker(land, 1.2)),
                foam: line(top.concat([top[0]]).map(q => Qt.point(q.x, q.y + 14)), waterLine, 3)
            };
        });
        landmarks = (map.landmarks || []).filter(m => landmarkOk(m)).map(m => ({
                    kind: m.kind,
                    x: m.x,
                    y: m.y,
                    parts: landmarkParts(m)
                }));
        pathParts = pathStrip(map.path || []);
        top3 = projects.filter(p => p.ranked).sort((a, b) => a.rank - b.rank).slice(0, 3);
        // The scene's extent: islands, landmarks and plots, with room for roofs and labels.
        let x0 = 1e9, y0 = 1e9, x1 = -1e9, y1 = -1e9;
        const grow = (x, y) => {
            const a = sx(x, y), b = sy(x, y);
            x0 = Math.min(x0, a);
            x1 = Math.max(x1, a);
            y0 = Math.min(y0, b);
            y1 = Math.max(y1, b);
        };
        for (const i of map.islands || [])
            for (const [x, y] of i.outline)
                grow(x, y);
        for (const m of (map.landmarks || []).filter(m => landmarkOk(m)))
            grow(m.x, m.y);
        for (const pl of map.plots || [])
            grow(pl.x, pl.y);
        bounds = x0 > x1 ? {
            x: 0,
            y: 0,
            w: 1,
            h: 1
        } : {
            x: x0 - 24,
            y: y0 - 80,
            w: x1 - x0 + 48,
            h: y1 - y0 + 100
        };
        if (!userMoved)
            fit();
    }

    // Jobs per machine: [{machine, n}] for running and for waiting.
    function jobCount(p, kind) {
        return machines.reduce((n, m) => n + (((p.jobsBy || {})[m] || {})[kind] || 0), 0);
    }
    readonly property int dockWaiting: dock.reduce((n, p) => n + jobCount(p, "waiting"), 0)
    // A project at the dock: rank, name, and its jobs when it has any.
    function dockLine(p) {
        const running = jobCount(p, "running"), waiting = jobCount(p, "waiting");
        return (p.ranked ? p.rank + "  " : "") + shortName(p.name) + (running ? ", " + tr("%1 running", running) : "") + (waiting ? ", " + tr("%1 waiting", waiting) : "");
    }
    function jobGroups(jobsBy) {
        const running = [], waiting = [];
        for (const m of machines) {
            const j = jobsBy[m] || {};
            if (j.running > 0)
                running.push({
                    machine: m,
                    n: j.running
                });
            if (j.waiting > 0)
                waiting.push({
                    machine: m,
                    n: j.waiting
                });
        }
        return {
            running: running,
            waiting: waiting
        };
    }
    function jobTotals(p, key) {
        return Object.values((p && p.jobsBy) || {}).reduce((a, j) => a + (j[key] || 0), 0);
    }

    // ---- Camera ------------------------------------------------------------------------------

    property real zoom: 1
    property real panX: 0
    property real panY: 0
    property bool userMoved: false
    readonly property real minZoom: 0.2
    readonly property real maxZoom: 2.5
    // Names show from this zoom up; below it only rank numbers show, and below rankZoom none.
    readonly property real nameZoom: 0.65
    readonly property real rankZoom: 0.3
    readonly property bool namesShown: zoom >= nameZoom
    readonly property bool ranksShown: zoom >= rankZoom

    function fit() {
        const w = viewport.width, h = viewport.height;
        if (w <= 0 || h <= 0)
            return;
        zoom = Math.max(minZoom, Math.min(maxZoom, Math.min(w / bounds.w, h / bounds.h)));
        panX = (w - bounds.w * zoom) / 2 - bounds.x * zoom;
        panY = (h - bounds.h * zoom) / 2 - bounds.y * zoom;
    }
    function zoomAt(px, py, factor) {
        const z = Math.max(minZoom, Math.min(maxZoom, zoom * factor));
        const wx = (px - panX) / zoom, wy = (py - panY) / zoom;
        zoom = z;
        panX = px - wx * z;
        panY = py - wy * z;
        userMoved = true;
    }
    // Moves the camera only when the plot is outside the view. True when it moved.
    function reveal(s) {
        const vx = panX + sx(s.x, s.y) * zoom, vy = panY + sy(s.x, s.y) * zoom;
        const m = gu * 2;
        if (vx < m || vx > viewport.width - m || vy < m * 2 || vy > viewport.height - m) {
            panX = viewport.width / 2 - sx(s.x, s.y) * zoom;
            panY = viewport.height / 2 - sy(s.x, s.y) * zoom;
            userMoved = true;
            return true;
        }
        return false;
    }

    // Tab and Shift+Tab step along the path, one project at a time.
    function step(dir) {
        const withProject = plots.filter(s => !s.free);
        if (!withProject.length)
            return;
        let i = withProject.findIndex(s => s.id === selectedId);
        i = i < 0 ? (dir > 0 ? 0 : withProject.length - 1) : (i + dir + withProject.length) % withProject.length;
        selectedId = withProject[i].id;
        reveal(withProject[i]);
    }
    focus: true
    Keys.onTabPressed: event => {
        step(1);
        event.accepted = true;
    }
    Keys.onBacktabPressed: event => {
        step(-1);
        event.accepted = true;
    }
    Keys.onEscapePressed: selectedId = ""

    function tip(s) {
        const p = s.p;
        const lines = [p.name, (p.ranked ? tr("Rank %1", p.rank) : tr("Not ranked")) + " · " + p.column + " · " + p.kind];
        for (const m of machines) {
            const j = (p.jobsBy || {})[m] || {};
            lines.push(tr("%1: level %2", m, (p.levels || {})[m] || "-") + ", " + tr("%1 running", j.running || 0) + ", " + tr("%1 waiting", j.waiting || 0));
        }
        lines.push(tr("Click for the menu. Tab steps along the path."));
        return lines.join("\n");
    }

    // ---- Pieces -------------------------------------------------------------------------------

    // One filled or stroked polygon from a part made by poly() or line().
    component Part: Shape {
        required property var part
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            fillColor: part.fill
            strokeColor: part.stroke
            strokeWidth: part.width
            joinStyle: ShapePath.RoundJoin
            capStyle: ShapePath.RoundCap
            PathPolyline {
                path: part.pts
            }
        }
    }

    // A worker: a head and a body in the machine's colour. Waiting workers are hollow.
    component Figure: Item {
        property color colour: "grey"
        property bool hollow: false
        width: 9
        height: 20
        Rectangle {
            x: 1.5
            width: 6
            height: 6
            radius: 3
            color: figure_fill(parent)
            border.width: 1
            border.color: parent.colour
        }
        Rectangle {
            y: 7
            width: 9
            height: 13
            radius: 3
            color: figure_fill(parent)
            border.width: 1
            border.color: parent.colour
        }
    }
    function figure_fill(f) {
        return f.hollow ? Qt.rgba(f.colour.r, f.colour.g, f.colour.b, 0.18) : f.colour;
    }

    // A machine's group of workers: its letter, then up to 4 figures, and a count when there are more.
    component Crew: Row {
        id: crew
        property string machine: ""
        property int n: 0
        property bool hollow: false
        readonly property color colour: world.machineColour(machine)
        spacing: 1.5
        Rectangle {
            visible: world.namesShown
            anchors.bottom: parent.bottom
            width: 12
            height: 12
            radius: 2
            color: crew.colour
            Text {
                anchors.centerIn: parent
                text: world.machineLetter(crew.machine)
                font.pixelSize: 10
                font.bold: true
                color: world.windowColor
            }
        }
        Repeater {
            model: Math.min(crew.n, 4)
            Figure {
                colour: crew.colour
                hollow: crew.hollow
            }
        }
        // Readable when the map is small: the count keeps its screen size, and the rows
        // make room for it.
        Item {
            visible: crew.n > 4
            anchors.bottom: parent.bottom
            width: count.width * count.scale
            height: count.height * count.scale
            Text {
                id: count
                anchors.left: parent.left
                anchors.bottom: parent.bottom
                scale: Math.max(1, 1 / world.zoom)
                transformOrigin: Item.BottomLeft
                text: "\u00d7" + crew.n
                font.pixelSize: 12
                font.bold: true
                color: crew.colour
            }
        }
    }

    // A label that keeps its screen size at every zoom.
    component Tag: Rectangle {
        id: tag
        property alias text: label.text
        property bool strong: false
        property color textColour: world.ink
        width: label.width + 8
        height: label.height + 2
        radius: 3
        color: Qt.rgba(world.cardColor.r, world.cardColor.g, world.cardColor.b, 0.86)
        border.width: 1
        border.color: world.mix(world.cardColor, world.ink, 0.16)
        scale: 1 / world.zoom
        transformOrigin: Item.Bottom
        property real maxWidth: 1e6
        property int maxLines: 2
        Text {
            id: label
            anchors.centerIn: parent
            width: Math.min(implicitWidth, tag.maxWidth)
            wrapMode: Text.Wrap
            maximumLineCount: tag.maxLines
            elide: Text.ElideRight
            horizontalAlignment: Text.AlignHCenter
            lineHeight: 0.9
            font.pointSize: world.fsSmall
            font.weight: tag.strong ? Font.DemiBold : Font.Normal
            color: tag.textColour
        }
    }

    // ---- Layout -------------------------------------------------------------------------------

    ColumnLayout {
        anchors.fill: parent
        spacing: Kirigami.Units.smallSpacing

        // The three top-ranked projects. A click lights up the building, and moves
        // the map only when the building is outside the view.
        RowLayout {
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing
            PlasmaComponents.Label {
                text: world.tr("Top 3")
                font.pointSize: world.fsSmall
                opacity: 0.62
            }
            Repeater {
                model: world.top3
                delegate: Rectangle {
                    id: chip
                    required property var modelData
                    required property int index
                    readonly property bool on: world.selectedId === modelData.id
                    Layout.maximumWidth: (world.width - world.gu * 7) / 3
                    implicitWidth: chipRow.implicitWidth + 10
                    implicitHeight: chipRow.implicitHeight + 4
                    radius: 3
                    color: on ? world.mix(world.cardColor, world.accent, 0.3) : chipHover.hovered ? world.mix(world.cardColor, world.ink, 0.1) : world.mix(world.cardColor, world.ink, 0.04)
                    border.width: 1
                    border.color: on ? world.accent : world.mix(world.cardColor, world.ink, 0.14)
                    HoverHandler {
                        id: chipHover
                        cursorShape: Qt.PointingHandCursor
                    }
                    TapHandler {
                        onTapped: {
                            const s = world.plots.find(q => !q.free && q.id === chip.modelData.id);
                            const moved = !!s && world.reveal(s);
                            world.selectedId = chip.on && !moved ? "" : chip.modelData.id;
                            world.forceActiveFocus();
                        }
                    }
                    RowLayout {
                        id: chipRow
                        anchors.fill: parent
                        anchors.leftMargin: 5
                        anchors.rightMargin: 5
                        spacing: 4
                        PlasmaComponents.Label {
                            text: chip.modelData.rank
                            font.pointSize: world.fsSmall
                            font.weight: Font.DemiBold
                            color: world.gold
                        }
                        PlasmaComponents.Label {
                            Layout.fillWidth: true
                            text: world.shortName(chip.modelData.name)
                            font.pointSize: world.fsSmall
                            elide: Text.ElideRight
                        }
                    }
                }
            }
            Item {
                Layout.fillWidth: true
            }
            PlasmaComponents.ToolButton {
                icon.name: "zoom-fit-best"
                display: PlasmaComponents.AbstractButton.IconOnly
                text: world.tr("Show the whole map")
                implicitWidth: Kirigami.Units.iconSizes.small + Kirigami.Units.smallSpacing * 2
                implicitHeight: implicitWidth
                onClicked: {
                    world.userMoved = false;
                    world.fit();
                    world.forceActiveFocus();
                }
                PlasmaComponents.ToolTip.visible: hovered
                PlasmaComponents.ToolTip.text: text
                PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
            }
        }

        PlasmaComponents.Label {
            Layout.fillWidth: true
            visible: text !== ""
            wrapMode: Text.Wrap
            font.pointSize: world.fsSmall
            color: Kirigami.Theme.negativeTextColor
            text: (world.map.error || "") !== "" ? world.tr("No world map: %1", world.map.error) : (world.map.plots || []).length === 0 ? world.tr("No world map yet. Add world.toml beside the project file.") : ""
        }

        // The map.
        Rectangle {
            id: viewport
            Layout.fillWidth: true
            Layout.fillHeight: true
            radius: 6
            color: world.water
            border.width: 1
            border.color: world.themed ? world.pt.border : world.mix(world.cardColor, world.ink, 0.11)
            clip: true
            onWidthChanged: if (!world.userMoved)
                world.fit()
            onHeightChanged: if (!world.userMoved)
                world.fit()

            DragHandler {
                id: pan
                target: null
                property real startX: 0
                property real startY: 0
                onActiveChanged: if (active) {
                    startX = world.panX;
                    startY = world.panY;
                    world.forceActiveFocus();
                }
                onTranslationChanged: if (active) {
                    world.panX = startX + translation.x;
                    world.panY = startY + translation.y;
                    world.userMoved = true;
                }
            }
            WheelHandler {
                acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
                onWheel: event => world.zoomAt(point.position.x, point.position.y, Math.pow(1.0015, event.angleDelta.y))
            }
            TapHandler {
                onTapped: {
                    world.forceActiveFocus();
                    world.selectedId = "";
                }
            }

            Item {
                id: scene
                x: world.panX
                y: world.panY
                scale: world.zoom
                transformOrigin: Item.TopLeft

                // Islands: a cliff edge, a line of surf and the land.
                Repeater {
                    model: world.islands
                    delegate: Item {
                        required property var modelData
                        z: -30
                        Part {
                            part: modelData.foam
                        }
                        Part {
                            part: modelData.cliff
                        }
                        Part {
                            part: modelData.top
                        }
                    }
                }
                Repeater {
                    model: world.pathParts
                    delegate: Part {
                        required property var modelData
                        part: modelData
                        z: -20
                    }
                }
                // Landmarks, stacked by position. The hill lies flat under everything else.
                Repeater {
                    model: world.landmarks
                    delegate: Item {
                        id: mark
                        required property var modelData
                        x: world.sx(modelData.x, modelData.y)
                        y: world.sy(modelData.x, modelData.y)
                        z: modelData.kind === "hill" ? -10 : modelData.kind === "bridge" ? -15 : (modelData.x + modelData.y) * 10
                        Repeater {
                            model: mark.modelData.parts
                            delegate: Part {
                                required property var modelData
                                part: modelData
                            }
                        }
                    }
                }

                // Buildings.
                Repeater {
                    model: world.plots
                    delegate: Item {
                        id: plot
                        required property var modelData
                        readonly property var s: modelData
                        readonly property bool selected: !s.free && world.selectedId === s.id
                        x: world.sx(s.x, s.y)
                        y: world.sy(s.x, s.y)
                        z: (s.x + s.y) * 10
                        opacity: s.column === "done" ? 0.55 : 1
                        // A ring on the ground marks the chosen building.
                        Part {
                            visible: plot.selected
                            part: world.poly([world.iso(-1.05, -1.0), world.iso(1.05, -1.0), world.iso(1.05, 1.75), world.iso(-1.05, 1.75)], Qt.rgba(world.accent.r, world.accent.g, world.accent.b, 0.22), world.accent)
                        }
                        Repeater {
                            model: plot.s.yard
                            delegate: Part {
                                required property var modelData
                                part: modelData
                            }
                        }
                        Repeater {
                            model: plot.s.parts
                            delegate: Part {
                                required property var modelData
                                part: modelData
                            }
                        }
                        // Hover and click area over the building.
                        Item {
                            x: -46
                            y: -world.shapeTop[plot.s.shape] - 6
                            width: 92
                            height: world.shapeTop[plot.s.shape] + 6 + 52
                            visible: !plot.s.free
                            HoverHandler {
                                id: plotHover
                                cursorShape: Qt.PointingHandCursor
                            }
                            // An exclusive grab, so the map's own tap (which clears the
                            // selection) does not fire too. A drag still pans the map.
                            TapHandler {
                                gesturePolicy: TapHandler.ReleaseWithinBounds
                                onTapped: {
                                    world.forceActiveFocus();
                                    world.selectedId = plot.s.id;
                                    menu.project = plot.s.p;
                                    menu.popup();
                                }
                            }
                            PlasmaComponents.ToolTip.visible: plotHover.hovered && !menu.visible
                            PlasmaComponents.ToolTip.text: plotHover.hovered && !plot.s.free ? world.tip(plot.s) : ""
                            PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                        }
                    }
                }

                // Workers: running ones in the yard, waiting ones in a line at the gate.
                Repeater {
                    model: world.plots.filter(s => !s.free && (s.jobs.running.length || s.jobs.waiting.length))
                    delegate: Item {
                        id: yard
                        required property var modelData
                        x: world.sx(modelData.x, modelData.y)
                        y: world.sy(modelData.x, modelData.y)
                        // Above the buildings, so that the next one never hides a count; under the names.
                        z: 50000 + (modelData.x + modelData.y + 1.3) * 10
                        opacity: modelData.column === "done" ? 0.55 : 1
                        Column {
                            x: world.iso(0.35, 1.25).x - width
                            y: world.iso(0.35, 1.25).y - height + 3
                            spacing: 1
                            Repeater {
                                model: yard.modelData.jobs.running
                                delegate: Crew {
                                    required property var modelData
                                    machine: modelData.machine
                                    n: modelData.n
                                }
                            }
                        }
                        Column {
                            x: world.iso(1.25, 1.95).x
                            y: world.iso(1.25, 1.95).y - height + 2
                            spacing: 1
                            Repeater {
                                model: yard.modelData.jobs.waiting
                                delegate: Crew {
                                    required property var modelData
                                    machine: modelData.machine
                                    n: modelData.n
                                    hollow: true
                                }
                            }
                        }
                    }
                }

                // Lost and found: jobs that belong to no project, by the harbour.
                Repeater {
                    model: world.landmarks.filter(m => m.kind === "lostfound")
                    delegate: Item {
                        id: lost
                        required property var modelData
                        x: world.sx(modelData.x, modelData.y)
                        y: world.sy(modelData.x, modelData.y)
                        z: 100000
                        readonly property var crews: world.machines.map(m => [m, (world.unsorted[m] || {}).running || 0, (world.unsorted[m] || {}).waiting || 0]).filter(c => c[1] + c[2] > 0)
                        Row {
                            x: 18
                            y: -14
                            spacing: 3
                            Repeater {
                                model: lost.crews
                                delegate: Row {
                                    required property var modelData
                                    spacing: 2
                                    Crew {
                                        machine: modelData[0]
                                        n: modelData[1]
                                    }
                                    Crew {
                                        machine: modelData[0]
                                        n: modelData[2]
                                        hollow: true
                                        visible: modelData[2] > 0
                                    }
                                }
                            }
                        }
                        Tag {
                            visible: world.namesShown
                            x: -width / 2
                            y: -height - 34
                            text: world.tr("Lost and found")
                            textColour: world.mix(world.ink, world.cardColor, 0.35)
                        }
                    }
                }

                // The dock: projects that have no plot yet.
                Repeater {
                    model: world.landmarks.filter(m => m.kind === "dock")
                    delegate: Item {
                        id: dockMark
                        required property var modelData
                        x: world.sx(modelData.x, modelData.y)
                        y: world.sy(modelData.x, modelData.y)
                        z: 100000
                        Repeater {
                            model: Math.min(world.dock.length, 4)
                            delegate: Rectangle {
                                required property int index
                                x: world.iso(0, -0.7 + 0.6 * index).x - 6
                                y: world.iso(0, -0.7 + 0.6 * index).y - 12
                                width: 12
                                height: 10
                                color: world.mix(world.wood, world.gold, 0.35)
                                border.width: 1
                                border.color: Qt.darker(world.wood, 1.6)
                            }
                        }
                        Tag {
                            visible: world.dock.length > 0 && world.ranksShown
                            // Grows down from the jetty, away from the names above it.
                            x: 14
                            y: 6
                            transformOrigin: Item.TopLeft
                            // A heading, up to six names and a "+N more" line: at most 8 lines.
                            maxLines: 8
                            text: world.namesShown ? world.tr("Dock, waiting for a plot:") + "\n" + world.dock.slice(0, 6).map(p => world.dockLine(p)).join("\n") + (world.dock.length > 6 ? "\n" + world.tr("+%1 more", world.dock.length - 6) : "") : world.tr("Dock: %1", world.dock.length) + (world.dockWaiting > 0 ? ", " + world.tr("%1 waiting", world.dockWaiting) : "")
                        }
                    }
                }

                // Names and ranks, on top of everything and the same size at every zoom.
                Repeater {
                    model: world.plots.filter(s => !s.free)
                    delegate: Item {
                        id: nameMark
                        required property var modelData
                        readonly property var s: modelData
                        readonly property bool selected: world.selectedId === s.id
                        x: world.sx(s.x, s.y)
                        y: world.sy(s.x, s.y) - world.labelHeight(s.shape)
                        z: 200000 + (selected ? 1000 : 0) + s.x + s.y
                        visible: world.ranksShown
                        Tag {
                            x: -width / 2
                            y: -height
                            strong: nameMark.selected
                            maxWidth: world.gu * 6.5
                            border.color: nameMark.selected ? world.accent : world.mix(world.cardColor, world.ink, 0.16)
                            textColour: nameMark.s.column === "done" ? world.mix(world.ink, world.cardColor, 0.4) : world.ink
                            text: (nameMark.s.p.ranked ? "<b><font color='" + (nameMark.s.band === "high" ? world.gold : world.mix(world.ink, world.cardColor, 0.25)) + "'>" + nameMark.s.p.rank + "</font></b>" + (world.namesShown ? "  " : "") : "") + (world.namesShown || !nameMark.s.p.ranked ? world.shortName(nameMark.s.p.name) : "")
                        }
                    }
                }
            }
        }
    }

    ProjectMenu {
        id: menu
        host: world.host
    }
}
