// Build Queue: the heavy-build queue at a glance. Whether the gate lets jobs start, what
// runs and what starts next, why jobs wait, how the queue grew over the last hour, and each
// Claude session with its worktrees, its jobs and its build priority. Machine resources are
// left out: Tasklens shows them beside this window.
// Data comes from $XDG_RUNTIME_DIR/buildqueue/queue.json, which ~/bin/buildqueue-fetch
// rewrites every five seconds. Colours and fonts come from the Plasma style, so the window
// matches the panels. The priority steppers run heavy-build-prio, and the Projects view runs
// `job project rank`, `set` and `unrank` on this PC; nothing else writes.
// The server button shows another machine's panel instead (a peer in
// ~/.config/buildqueue/peers): the fetch copies that machine's queue.json to
// $XDG_RUNTIME_DIR/buildqueue/servers/<host>.json, and the steppers then run there over ssh.
// Run as a window with ~/bin/buildqueue-window, which starts the fetch and sets
// QML_XHR_ALLOW_FILE_READ=1 so the widget may read the file.

import QtCore
import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.plasma.core as PlasmaCore
import org.kde.plasma.components as PlasmaComponents
import org.kde.plasma.extras as PlasmaExtras
import org.kde.plasma.plasma5support as P5Support
import org.kde.kirigami as Kirigami

PlasmoidItem {
    id: root

    readonly property string dataDir: StandardPaths.writableLocation(StandardPaths.RuntimeLocation) + "/buildqueue"
    readonly property url dataFile: dataDir + "/queue.json"
    // The machine whose panel is shown: "" for this PC, else a peer's ssh host.
    property string server: ""
    readonly property url serverFile: server === "" ? dataFile : dataDir + "/servers/" + server + ".json"
    // This PC's own data. It holds the peer list and the theme, whichever server is shown.
    property var localQ: ({})
    // The data shown: this PC's, or the chosen server's.
    property var q: ({
            updated: 0,
            error: ""
        })
    property string lastText: ""
    property string lastLocalText: ""
    // The peers to switch to, with whether their data is fresh.
    readonly property var servers: localQ.peers || []
    readonly property var serverPeer: servers.find(p => p.host === server) || null
    // A job system worker that runs no Build Queue of its own (hawk, mac): its tab shows only
    // its Machines row, from this PC's job status. "" while a queue is shown.
    property string worker: ""
    readonly property var workers: {
        const me = (localQ.machine || {}).name;
        const all = ((localQ.remote || {}).workers || []).concat(...servers.map(p => p.fresh ? p.workers || [] : []));
        const out = [];
        for (const w of all.filter(w => !root.lastWorker(w)).concat(all.filter(w => root.lastWorker(w))))
            if (w.host !== me && !servers.some(p => p.host === w.name || (w.host && (p.machine || {}).name === w.host)) && !out.some(o => o.name === w.name))
                out.push(w);
        return out;
    }

    Settings {
        category: "BuildQueue"
        property alias server: root.server
        property alias worker: root.worker
    }
    property double now: Date.now()
    // When the fetch last wrote, with data or only an error. q.updated is when the data shown
    // was made, which an error-only write leaves alone.
    property double fetched: 0
    // The fetch writes every 5 s, so 30 s without a new file means it has stopped.
    readonly property bool stale: fetched > 0 && now - fetched > 30000
    readonly property string problem: worker !== "" && workers.length > 0 && !workers.some(w => w.name === worker) ? i18n("%1 is not in job status now", worker)
        : stale && server !== "" ? i18n("No new data from %1 for %2", server, dur((now - fetched) / 1000)) + (serverPeer && serverPeer.error ? ": " + serverPeer.error : "")
        : stale ? i18n("No new data for %1: is buildqueue-fetch running?", dur((now - fetched) / 1000))
        : server !== "" && !serverPeer ? i18n("%1 is no longer in ~/.config/buildqueue/peers", server)
        : server !== "" && q.updated === 0 ? i18n("No data from %1 yet", server) + (serverPeer.error ? ": " + serverPeer.error : "")
        : q.updated === 0 && now - startedAt > 15000 ? i18n("No data in %1. Start the window with buildqueue-window.", dataFile)
        : (q.error || scopeError)
    readonly property double startedAt: Date.now()

    readonly property var running: q.running || []
    readonly property var waiting: q.waiting || ({
            count: 0,
            oldest: 0,
            causes: []
        })
    readonly property var velocity: q.velocity || ({
            finished: {}
        })
    // Work only, or everything: ~/.config/view-scope through the fetch, for the whole desktop.
    // The fetch marks personal rows. The totals keep counting every job.
    property string scopeWanted: ""
    property string scopeError: ""
    property int scopeCount: 0
    readonly property bool showPersonal: (scopeWanted || localQ.viewScope || "work") === "all"
    function inScope(row) {
        return showPersonal || row.personal !== true;
    }
    readonly property var shownRunning: running.filter(inScope)
    readonly property var projects: (showPersonal ? q.projects : q.projectsWork || q.projects) || []
    // What the switch hides on the page shown.
    readonly property int scopeHidden: showPersonal ? 0 : pageMode === "projects" ? boardProjects.length - shownProjects.length
        : (q.projects || []).reduce((n, s) => n + (s.lanes || []).filter(l => l.personal === true).length, 0)
    function setScope(word) {
        scopeWanted = word;
        scopeError = "";
        scopeWait.restart();
        // The number is a shell comment: a source that still runs would not start again.
        scopeCount += 1;
        scopeShell.connectSource("\"$HOME/bin/view-scope\" " + word + " # " + scopeCount);
    }
    P5Support.DataSource {
        id: scopeShell
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source);
            const code = data["exit code"];
            if (code !== 0)
                root.scopeError = String(data.stderr || "").trim().split("\n").pop() || i18n("view-scope failed (exit %1)", code);
            if (code !== 0 && code !== 3)
                root.scopeWanted = "";
        }
    }
    // The fetch writes every 5 s. After 15 s the file decides, also when it was changed elsewhere.
    Timer {
        id: scopeWait
        interval: 15000
        onTriggered: root.scopeWanted = ""
    }
    onLocalQChanged: {
        if (scopeWanted !== "" && localQ.viewScope === scopeWanted)
            scopeWanted = "";
    }
    onShowPersonalChanged: Qt.callLater(syncRankModel)
    readonly property var gate: q.gate || ({
            state: "unknown"
        })
    readonly property var slots: q.slots || ({})
    // Why the first job in line waits (its newest wait line), or null.
    readonly property var headWait: q.headWait || null
    // jobd starts nothing while the first job in line waits for memory pressure, its own
    // or the desktop's (claude.slice): the banner says PAUSED then, even with the gate open.
    readonly property bool jobdPaused: !!headWait && ["interactive", "pressure", "cpu-pressure"].indexOf(headWait.kind) >= 0
    readonly property string gateState: gate.state === "open" && jobdPaused ? "paused" : gate.state
    // Running jobs jobd counts against the job limit: all but the idle ones it flags.
    readonly property int countedRunning: running.length - (slots.idle || 0)
    readonly property var nextJobs: (q.next || []).filter(inScope).slice(0, 4)
    // Builds sent to other machines with the job system (`job run --on WORKER`).
    readonly property var remote: q.remote || ({})
    readonly property var remoteRunning: remote.running || []
    readonly property var remoteWorkers: remote.workers || []
    // The worker to suggest for a job that could run remotely: a Linux worker that is not frozen.
    readonly property string remoteTarget: remote.target || ""

    function remoteHint(job) {
        return remoteTarget !== "" && job.remoteOk === true;
    }

    // Which queue holds a job: jobd, or heavy-build's own queue.
    function queueName(job) {
        return job.queue === "jobd" ? "jobd" : "hb";
    }

    // Other machines running this widget, read by the fetch script over ssh.
    readonly property var peers: q.peers || []
    // Remote jobs sent from this machine and from the peers.
    readonly property var allRemoteRunning: peers.reduce((all, p) => all.concat(p.fresh ? p.running || [] : []), remoteRunning.slice()).filter(inScope)

    // A worker report that loses to any other report of the same name: one this machine cannot
    // reach, one that is closed or gives no answer (only fleet sampler numbers), or an old one.
    function lastWorker(w) {
        return w.state === "unreachable" || !!w.notRouted || !!w.stale;
    }

    // A fleet sample older than 25 min is stale: the sampler runs every 10, so it has missed two.
    // Its row is greyed and says so, and a dead sampler never looks like a quiet host.
    function sampleStale(at) {
        return typeof at === "number" && at > 0 && now / 1000 - at > 25 * 60;
    }

    // How old a not-routed worker's fleet sampler numbers are, as "8 min".
    function sampleAge(m) {
        return typeof m.sampleAt === "number" ? dur(Math.max(0, now / 1000 - m.sampleAt)) : "";
    }

    // This PC first, then the peers, then the job system's workers. A worker that is this PC
    // or a peer (same hostname) adds its worker state to that row instead of a row of its own.
    readonly property var machines: {
        const rows = q.machine ? [Object.assign({}, q.machine)] : [];
        for (const p of peers)
            rows.push(Object.assign({}, p.machine || {}, {
                name: (p.machine || {}).name || p.host,
                label: p.host,
                local: false,
                peer: true,
                fresh: p.fresh,
                peerAge: p.age,
                peerError: p.error
            }));
        // A worker this machine cannot reach comes last, so a peer's report of it wins.
        const reports = remoteWorkers.concat(...peers.map(p => p.fresh ? (p.workers || []).map(w => Object.assign({}, w, {
                    via: p.host
                })) : []));
        const workers = reports.filter(w => !root.lastWorker(w)).concat(reports.filter(w => root.lastWorker(w)));
        for (const w of workers) {
            const same = rows.find(r => r.workerName === w.name || (w.host && r.name === w.host) || (!r.local && !r.peer && r.name === w.name));
            if (!same)
                rows.push(Object.assign({}, w, {workerName: w.name}));
            else if (!same.workerName)
                Object.assign(same, {
                    workerName: w.name,
                    active: w.active,
                    frozen: w.frozen,
                    booked: w.booked,
                    bookedNote: w.bookedNote,
                    bookedEnd: w.bookedEnd,
                    ok: w.ok,
                    failed: w.failed,
                    threads: w.threads,
                    memHigh: w.memHigh,
                    state: w.state,
                    presence: w.presence,
                    mode: w.mode,
                    slurm: w.slurm
                });
        }
        // The fleet sampler (this PC's file, whichever tab is shown): GPU numbers for the rows
        // above, and a row for each sampled host jobd does not run on.
        const fleet = (localQ.fleet && localQ.fleet.at ? localQ.fleet : q.fleet) || {};
        const hosts = fleet.hosts || {};
        const leases = fleet.gpuLeases || {};
        const slurm = fleet.slurm || null;
        const used = {};
        const extra = name => Object.assign(leases[name] ? {gpuLease: leases[name]} : {}, slurm && slurm.host === name ? {slurmCounts: slurm} : {});
        for (const r of rows) {
            const key = [r.local ? q.name : "", r.label, r.workerName, r.name].find(k => k && hosts[k]);
            if (!key)
                continue;
            used[key] = true;
            const h = hosts[key];
            if (!r.gpu && h.gpu)
                Object.assign(r, {gpu: h.gpu, gpuUtil: h.gpuUtil, gpuMemMib: h.gpuMemMib, gpuMemTotalMib: h.gpuMemTotalMib, gpuSampleAt: fleet.at});
            Object.assign(r, extra(key));
        }
        for (const name of Object.keys(hosts).sort())
            if (!used[name])
                rows.push(Object.assign({}, hosts[name], {name: name, label: name, notJobd: true, sampleAt: fleet.at}, extra(name)));
        return rows;
    }
    // The Machines card's rows: all of them, or only the worker whose tab is shown.
    readonly property var shownMachines: worker === "" ? machines : machines.filter(m => m.workerName === worker || (!m.local && !m.peer && m.name === worker))
    // The worker that takes marked jobs, here or on a fresh peer.
    readonly property var targets: peers.reduce((all, p) => p.fresh && p.target ? all.concat([p.target]) : all, remoteTarget ? [remoteTarget] : [])

    // 7.5 below 10, whole numbers above.
    function num(x) {
        return x === null || x === undefined || isNaN(x) ? "–" : x < 10 ? (Math.round(x * 10) / 10).toString() : Math.round(x).toString();
    }

    // Whether a row has this machine's own measurements: this PC, or a peer with fresh data.
    function measured(m) {
        return m.local || (m.peer && m.fresh);
    }

    function machineState(m) {
        const age = oldStatus(m) ? i18n("status from %1 ago", dur(Math.max(0, now / 1000 - m.listedAt))) + " · " : "";
        return age + currentState(m);
    }

    function currentState(m) {
        if (m.peer && !m.fresh)
            return m.peerAge !== null && m.peerAge !== undefined ? i18n("no update for %1", dur(m.peerAge)) : i18n("no data") + (m.peerError ? ": " + m.peerError : "");
        if (m.state === "unreachable")
            return i18n("%1 cannot reach it", q.name || serverLabel(server));
        if (m.notRouted || m.notJobd)
            return [m.closed ? i18n("closed to jobs") : m.state === "not listed" ? i18n("not in job status") : m.notRouted ? i18n("no answer from job status") : i18n("not a jobd worker"), m.sampleError ? m.sampleError
                : sampleStale(m.sampleAt) ? i18n("stale: sampled %1 ago", sampleAge(m)) : i18n("sampled %1 ago", sampleAge(m))].concat(fleetNotes(m)).join(" · ");
        if (m.booked)
            return i18n("booked") + (m.bookedNote ? ": " + m.bookedNote : "") + (m.bookedEnd ? ", " + i18n("until %1", m.bookedEnd.substr(11, 5)) : "") + (m.via && !m.peer ? " · " + i18n("via %1", m.via) : "");
        const parts = [];
        if (m.local)
            parts.push(i18n("builds here"));
        if (m.workerName && (m.state === "available" || m.state === "busy") && !m.frozen)
            parts.push(m.state === "busy" ? i18n("busy") : i18n("available"));
        if (m.workerName)
            parts.push(m.frozen ? i18n("frozen") : m.presence === "here" ? i18n("owner here") : m.presence === "remote" ? i18n("owner on remote")
                : m.presence === "away" ? i18n("owner away") : m.active ? i18n("owner at it") : i18n("owner away"));
        if (m.workerName && targets.indexOf(m.workerName) >= 0)
            parts.push(i18n("takes marked jobs"));
        if (m.via && !m.peer)
            parts.push(i18n("via %1", m.via));
        return parts.concat(fleetNotes(m)).join(" · ");
    }

    // A worker row that rests only on a job status answer older than 5 minutes.
    function oldStatus(m) {
        return !!m.stale && !m.local && !m.peer && !m.notRouted;
    }

    // Slurm and GPU lease notes for a machine row: vega's Slurm mode (job status), rigel's
    // Slurm counts and the gpu-lease hosts (fleet sampler and gpus.toml).
    function fleetNotes(m) {
        const notes = [];
        if (m.mode === "slurm")
            notes.push(m.slurm ? i18n("Slurm mode, %1 partition", m.slurm.partition || "?") : i18n("Slurm mode"));
        if (m.slurmCounts)
            notes.push(i18n("Slurm: %1 running, %2 held (%3 for a GPU)", m.slurmCounts.running || 0, m.slurmCounts.held || 0, m.slurmCounts.held_gpu || 0));
        if (m.gpuLease)
            notes.push(leaseText(m.gpuLease));
        return notes;
    }

    // A GPU lease host's state, from jobw lease-state (the office asks once a minute): held
    // with the time left and the lease id's first 8 characters, broken, used by another
    // container, or free. The holder is not recorded on the host.
    function leaseText(l) {
        if (l.state !== "known")
            return l.error ? i18n("GPU lease: state not read (%1)", l.error) : i18n("GPU lease: state not available yet");
        // An old answer says nothing about now: never "free" from it. The age is checked here
        // too (3 minutes, as in the fetch), for when the fetch itself has stopped.
        if (l.stale || now / 1000 - l.at > 180)
            return i18n("GPU lease: not known, last read %1 ago", dur(Math.max(0, now / 1000 - l.at))) + (l.error ? " (" + l.error + ")" : "");
        const parts = (l.gpus || []).map(g => g.status === "held" && typeof g.until === "number"
            ? i18n("held, %1 left (lease %2, holder not recorded)", dur(Math.max(0, g.until - now / 1000)), g.lease)
            : g.status === "broken" ? i18n("broken (lease %1)", g.lease) : i18n("%1 (lease %2)", g.status, g.lease));
        const text = parts.length ? parts.join(", ") : (l.busy || []).length ? i18n("GPU used by another container") : i18n("free");
        return i18n("GPU lease: %1", text);
    }

    // The machine a running job is on: a jobd worker's name, else this machine.
    function jobMachine(job) {
        return job.machine || q.name || serverLabel(server);
    }

    // A time from epoch seconds: "13:05" today, else "Mon 28 Dec 13:05".
    function clock(s) {
        const d = new Date(s * 1000);
        return d.toDateString() === new Date(now).toDateString() ? Qt.formatDateTime(d, "HH:mm") : Qt.formatDateTime(d, "ddd d MMM HH:mm");
    }

    // One attempt of a job tried on more than one machine: where, when and how it ended.
    function attemptText(a) {
        const where = a.machine || q.name || serverLabel(server);
        if (!a.end)
            return i18n("%1 since %2", where, clock(a.start));
        const how = a.reason === "mizar-fail" ? i18n("failed (exit %1), run again on the office", a.exit)
            : a.reason === "route-not-run" ? i18n("not run there (exit %1), back in line", a.exit)
            : a.exit === 0 ? i18n("passed") : i18n("%1 (exit %2)", a.reason || i18n("ended"), a.exit);
        return i18n("%1 at %2: %3", where, clock(a.start), how);
    }

    // Why jobd put a job where it is, from its last placement line, and its earlier attempts.
    function routeTip(job) {
        const lines = [];
        const p = job.place;
        if (p) {
            const scores = (p.scores || []).map(s => s[0] + " " + num(s[1])).join(", ");
            lines.push(p.mode === "live" ? i18n("Placement: %1 (%2). Load scores, lower is freer: %3", p.pick, p.reason, scores)
                : i18n("Placement (%1 mode, only a suggestion): pick %2, jobd used %3 (%4). Load scores, lower is freer: %5", p.mode, p.pick, p.was, p.reason, scores));
        }
        for (const a of job.tries || [])
            lines.push(i18n("Earlier try: %1", attemptText(a)));
        return lines.join("\n");
    }

    readonly property var tried: (q.tried || []).filter(inScope)
    readonly property var mizarLocal: q.mizarLocal || []

    function machineTip(m) {
        if (m.notRouted)
            return [m.why || "",
                m.sampleError ? i18n("Fleet sampler: %1", m.sampleError) : i18n("CPU, GPU and memory from the fleet sampler, which reads every 10 minutes. This reading is %1 old.", sampleAge(m)),
                i18n("Its live state shows here once job status lists it.")].join("\n");
        if (m.notJobd)
            return [i18n("%1 is not a jobd worker: jobd sends it no jobs.", m.name),
                m.sampleError ? i18n("Fleet sampler: %1", m.sampleError) : i18n("CPU, GPU and memory from the fleet sampler, which reads every 10 minutes. This reading is %1 old.", sampleAge(m))].concat(fleetNotes(m)).join("\n");
        const lines = [m.local ? (server === "" ? i18n("%1 (%2), this computer: jobd and heavy-build run jobs here.", root.serverLabel(""), m.name) : i18n("%1 (%2), the machine this panel shows: jobd and heavy-build run jobs there.", server, m.name)) : m.peer ? i18n("%1 (%2): read from its own Build Queue over ssh.", m.label, m.name) : i18n("Worker %1, from job status.", m.name)];
        if (m.peer && m.peerError)
            lines.push(i18n("Last read failed: %1", m.peerError));
        if (m.cpus)
            lines.push(i18n("%1 cores, load %2", m.cpus, num(m.load)));
        if (measured(m) && m.coresBusy !== null && m.coresBusy !== undefined)
            lines.push(i18n("Busy cores: %1, of which builds %2", num(m.coresBusy), num(m.coresBuilds)));
        if (measured(m))
            lines.push(i18n("Builds use %1 GiB of memory", num(m.memBuildsGib)));
        if (m.threads)
            lines.push(i18n("Jobs capped at %1 threads and %2 memory", m.threads, m.memHigh));
        if (m.workerName)
            lines.push(i18n("As job system worker %1, last hour: %2 ok, %3 failed", m.workerName, m.ok || 0, m.failed || 0));
        if (typeof m.gpuSampleAt === "number")
            lines.push(i18n("GPU from the fleet sampler, %1 old", sampleAge({sampleAt: m.gpuSampleAt})));
        if (m.slurm)
            lines.push(i18n("Slurm job defaults: partition %1, %2 cores, %3 GiB, %4 min", m.slurm.partition || "?", m.slurm.cpus || "?", m.slurm.mem_gib || "?", m.slurm.time_min || "?"));
        lines.push(...fleetNotes(m).filter(n => !n.startsWith(i18n("Slurm mode"))));
        return lines.join("\n");
    }

    // Cores in use: builds, then the rest. A worker has only its load average.
    function cpuParts(m) {
        if ((m.notRouted || m.notJobd) && typeof m.cpuBusyPct === "number")
            return [[Math.min(m.cpus || 0, m.cpuBusyPct / 100 * (m.cpus || 0)), root.tint(0.35)]];
        if (measured(m) && m.coresBusy !== null && m.coresBusy !== undefined)
            return [[Math.min(m.coresBuilds, m.coresBusy), root.muted(Kirigami.Theme.linkColor)], [Math.max(0, m.coresBusy - m.coresBuilds), root.tint(0.35)]];
        return [[Math.min(m.load || 0, m.cpus || 0), root.tint(0.35)]];
    }

    function cpuText(m) {
        if ((m.notRouted || m.notJobd) && typeof m.cpuBusyPct === "number")
            return i18n("%1% of %2 threads", Math.round(m.cpuBusyPct), m.cpus);
        if (measured(m) && m.coresBusy !== null && m.coresBusy !== undefined)
            return i18n("%1 of %2 cores", num(m.coresBusy), m.cpus);
        return i18n("load %1 of %2", num(m.load), m.cpus);
    }

    // Memory in use: builds, then the rest.
    function memParts(m) {
        const used = Math.max(0, (m.memTotalGib || 0) - (m.memAvailGib || 0));
        const builds = measured(m) ? Math.min(m.memBuildsGib || 0, used) : 0;
        return [[builds, root.muted(Kirigami.Theme.linkColor)], [used - builds, root.tint(0.35)]];
    }

    readonly property var history: q.history || []

    // Lane name -> true or false, for lanes the owner opened or closed. The top lane starts open.
    property var expanded: ({})
    // The Sessions list: "session" groups jobs by owning session, "queue" lists them in run order.
    property string listMode: "session"
    readonly property var queueRows: (q.queue || []).filter(inScope)
    // A priority change in flight: the rule name, until the next fetch shows it.
    property string prioBusy: ""

    // The page shown: "queue" (the default, not saved) or "projects". The Projects view
    // reads this PC's projectBoard from queue.json, whichever server tab was last used.
    property string pageMode: "queue"
    readonly property bool queueShown: pageMode !== "projects"
    // The Projects view as a list (the default at every start, not saved) or as the World
    // map, an experiment in WorldView.qml.
    property string projectsMode: "list"
    readonly property bool projListShown: !queueShown && projectsMode === "list"
    readonly property var board: localQ.projectBoard || ({})
    readonly property var boardProjects: board.projects || []
    readonly property var shownProjects: showPersonal ? boardProjects : boardProjects.filter(p => p.kind !== "personal")
    readonly property var boardMachines: board.machines || []

    // Project P's level on MACHINE. A machine whose ranking is off does not use the level, and
    // one with another revision of the list may use a different one.
    function boardLevel(p, machine) {
        const info = (board.machineInfo || {})[machine] || {};
        if (info.mode === "off")
            return i18n("off");
        const own = (p.levels || {})[machine] || "-";
        const level = own === "-" && !p.ranked ? i18n("normal (no rank)") : own;
        return info.sameRev === false ? i18n("%1 (other list)", level) : level;
    }
    readonly property var rankedProjects: boardProjects.filter(p => p.ranked).sort((a, b) => a.rank - b.rank)
    readonly property var shownUnranked: shownProjects.filter(p => !p.ranked)
    // A project change in flight: {id, what: "rank" | "column" | "unrank", value, at, source,
    // rev, ended, note}. It stays until the board shows it, the command fails, or 15 s pass
    // after the command ended well. The command may take two minutes.
    property var projPending: null
    property int projCount: 0
    readonly property string rankDecides: i18n("The project ranking decides now. Change it in the Projects view.")
    property string projError: ""
    // The message about a late change, and the list revision it was made at.
    property var projLate: null

    // Runs one `job project` write on this PC. Only one at a time.
    function projectCmd(args, pending) {
        if (projPending !== null)
            return;
        projError = "";
        // The number is a shell comment: it tells a late answer from the answer to a retry.
        projCount += 1;
        const source = quote(board.tool || "job") + " project " + args.map(quote).join(" ") + " --by oystein # " + projCount;
        projPending = Object.assign({
            at: Date.now(),
            source: source,
            rev: board.rev || "",
            ended: 0,
            note: ""
        }, pending);
        projShell.connectSource(source);
    }

    function rankProject(id, pos) {
        projectCmd(["rank", id, String(pos)], {
            id: id,
            what: "rank",
            value: pos
        });
    }

    // A drop in the ranking list. While projects are hidden, a row's place in the list is not
    // its rank: the project goes right below the row above it, or right above the row below it.
    function dropProject(id, row) {
        const others = rankedProjects.map(p => p.id).filter(x => x !== id);
        const above = row > 0 ? rankModel.get(row - 1).pid : "";
        const below = row + 1 < rankModel.count ? rankModel.get(row + 1).pid : "";
        const at = above !== "" ? others.indexOf(above) + 1 : others.indexOf(below);
        if ((above === "" && below === "") || at < 0 || (above !== "" && at === 0)) {
            rankKey = "";
            syncRankModel();
            return;
        }
        rankProject(id, at + 1);
    }

    function setProjectColumn(id, column) {
        projectCmd(["set", id, "column=" + column], {
            id: id,
            what: "column",
            value: column
        });
    }

    function unrankProject(id) {
        projectCmd(["unrank", id], {
            id: id,
            what: "unrank",
            value: null
        });
    }

    // Clears the pending change once the board shows it. After a command that ended well, a
    // new revision of the list is enough: the real rank can differ from the one asked for.
    function checkPending() {
        const w = projPending;
        if (w === null) {
            // A late change that the board shows by now: its message is no longer true.
            if (projLate !== null && projError === projLate.error && (board.rev || "") !== projLate.rev) {
                projError = "";
                projLate = null;
            }
            syncRankModel();
            return;
        }
        const p = ((localQ.projectBoard || {}).projects || []).find(x => x.id === w.id);
        const shown = !!p && ((w.what === "rank" && p.ranked && p.rank === w.value) || (w.what === "column" && p.column === w.value) || (w.what === "unrank" && !p.ranked));
        const done = shown || (w.ended > 0 && (board.rev || "") !== w.rev);
        if (done || (w.ended > 0 ? Date.now() - w.ended > 15000 : Date.now() - w.at > 150000)) {
            if (!done) {
                projError = w.ended > 0 ? i18n("The change to %1 was saved, but this board does not show it yet. %2", w.id, w.note) : i18n("No answer about the change to %1", w.id);
                projLate = {
                    error: projError,
                    rev: board.rev || ""
                };
            }
            // Not the order that was dropped: draw the list again from the real one.
            if (!shown)
                rankKey = "";
            projPending = null;
        }
        syncRankModel();
    }
    // Later, not at once: the lists made from `board` may not have caught up yet.
    onBoardChanged: Qt.callLater(checkPending)

    // The rank list's rows. Rebuilt only when the ranked order changes, and never while a
    // row is dragged or a rank change waits, so the dropped order stays on screen.
    property bool rankDragging: false
    property string rankKey: ""
    ListModel {
        id: rankModel
    }
    function syncRankModel() {
        if (rankDragging || (projPending !== null && projPending.what !== "column"))
            return;
        const ranked = ((localQ.projectBoard || {}).projects || []).filter(p => p.ranked && (showPersonal || p.kind !== "personal")).sort((a, b) => a.rank - b.rank);
        const key = ranked.map(p => p.id).join("\u0000");
        if (key === rankKey)
            return;
        rankKey = key;
        rankModel.clear();
        for (const p of ranked)
            rankModel.append({
                pid: p.id
            });
    }
    function projectById(id) {
        return boardProjects.find(p => p.id === id) || ({});
    }

    P5Support.DataSource {
        id: projShell
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source);
            const code = data["exit code"];
            const mine = root.projPending !== null && root.projPending.source === source;
            const text = String(data.stderr || (code !== 0 ? data.stdout : "") || "").trim().split("\n").pop();
            if (code === 0 && mine)
                root.projPending = Object.assign({}, root.projPending, {
                    ended: Date.now(),
                    note: text
                });
            else if (code !== 0 && (mine || root.projPending === null)) {
                root.projError = text || i18n("job project failed with exit %1", code);
                root.projPending = null;
                root.rankKey = "";
                root.syncRankModel();
            }
            root.load();
        }
    }

    preferredRepresentation: fullRepresentation
    Plasmoid.backgroundHints: PlasmaCore.Types.DefaultBackground

    // On an error the fetch writes only the error, so the last data and its time stay.
    function merged(text, prev) {
        try {
            const next = JSON.parse(text);
            return next.running ? next : Object.assign({}, prev, {
                error: next.error
            });
        } catch (err) {
            return Object.assign({}, prev, {
                error: String(err)
            });
        }
    }

    function read(file, done) {
        const xhr = new XMLHttpRequest();
        xhr.onreadystatechange = () => {
            if (xhr.readyState === XMLHttpRequest.DONE)
                done(xhr.responseText);
        };
        xhr.open("GET", file);
        xhr.send();
    }

    function load() {
        const shown = server;
        read(dataFile, text => {
            root.now = Date.now();
            // An unchanged file means nothing new, so nothing is rebuilt.
            if (!text || text === root.lastLocalText)
                return;
            root.lastLocalText = text;
            root.localQ = root.merged(text, root.localQ);
            if (shown === "" && root.server === "") {
                root.lastText = text;
                root.fetched = JSON.parse(text).updated || 0;
                root.q = root.localQ;
            }
        });
        if (shown === "")
            return;
        read(serverFile, text => {
            if (!text || text === root.lastText || root.server !== shown)
                return;
            root.lastText = text;
            try {
                root.fetched = JSON.parse(text).updated || 0;
            } catch (err) {}
            root.q = root.merged(text, root.q);
        });
    }

    // Shows another machine's panel, or this PC's for "". The old data goes at once, so one
    // machine's jobs never show under another's name.
    function showServer(host) {
        worker = "";
        if (host === server)
            return;
        server = host;
        lastText = "";
        fetched = 0;
        q = host === "" ? localQ : {
            updated: 0,
            error: ""
        };
        if (host === "")
            fetched = localQ.updated || 0;
        load();
    }

    // Shows one job system worker's row. Its data is in this PC's job status, so this PC's
    // queue is loaded underneath.
    function showWorker(name) {
        showServer("");
        worker = name;
    }

    // A machine's short name: "home" or "office", from the fetch, else its hostname.
    function serverLabel(host) {
        return host !== "" ? host : localQ.name || (localQ.machine || {}).name || i18n("This PC");
    }

    // 45 s, 12 min, 3 h 5 min.
    function dur(s) {
        if (s === null || s === undefined)
            return "–";
        s = Math.round(s);
        if (s < 60)
            return i18n("%1 s", s);
        const m = Math.round(s / 60);
        if (m < 60)
            return i18n("%1 min", m);
        const h = Math.floor(m / 60), rest = m % 60;
        return rest ? i18n("%1 h %2 min", h, rest) : i18n("%1 h", h);
    }

    // The plain words for a wait cause, from the first word of heavy-build's reason.
    function causeLabel(kind) {
        const labels = {
            pressure: i18n("held by memory pressure"),
            memory: i18n("not enough memory for it"),
            starve: i18n("behind a job that waited too long"),
            behind: i18n("behind an older job"),
            interactive: i18n("keeping the desktop responsive"),
            hold: i18n("new jobs on hold"),
            critical: i18n("a critical job goes first"),
            key: i18n("same tree already building"),
            cores: i18n("not enough CPU cores"),
            "app-cap": i18n("all app-run slots in use"),
            // jobd's other wait reasons (admit.py and daemon.py), 2026-12-21.
            reserve: i18n("memory kept for a job that waited long"),
            "reserve-pass": i18n("memory kept for a job that waited long"),
            jobs: i18n("all job slots in use"),
            "cpu-pressure": i18n("held by CPU pressure"),
            "slice-cap": i18n("the builds memory cap is full"),
            gpu: i18n("waiting for a GPU slot"),
            "gpu-alone": i18n("waiting to have the GPU alone"),
            "gpu-eval": i18n("waiting for a GPU slot"),
            vram: i18n("not enough GPU memory"),
            "vram-floor": i18n("GPU memory kept free for the desktop"),
            "wine-gap": i18n("spacing between Wine runs"),
            desk: i18n("a desk-lane job waits for room"),
            "critical-first": i18n("a critical job goes first"),
            "small-first": i18n("a short job goes first")
        };
        return labels[kind] || kind;
    }

    function isAppRun(b) {
        return b.cls === "app-run";
    }

    function laneOpen(name, index) {
        return expanded[name] === undefined ? index === 0 : expanded[name];
    }

    function toggleLane(name, index) {
        const next = Object.assign({}, expanded);
        next[name] = !laneOpen(name, index);
        expanded = next;
    }

    // Runs heavy-build-prio. Each command runs once and its source is dropped when it ends.
    P5Support.DataSource {
        id: shell
        engine: "executable"
        onNewData: (source, data) => {
            disconnectSource(source);
            root.prioBusy = "";
            root.load();
        }
    }

    function quote(s) {
        return "'" + String(s).replace(/'/g, "'\\''") + "'";
    }

    // Moves a session's or worktree's rule one step: low, normal (no rule) or high.
    function setTheme(name) {
        shell.connectSource("os-theme " + quote(name));
    }

    function shiftPrio(match, current, delta) {
        const next = Math.max(-1, Math.min(1, prioStep(current) + delta));
        if (!match || next === prioStep(current))
            return;
        prioBusy = match;
        const cmd = next === 0 ? "heavy-build-prio clear --by oystein " + quote(match)
            : "heavy-build-prio set --by oystein " + quote(match) + " " + (next > 0 ? "high" : "low") + " " + quote("Build Queue panel");
        // On another machine's panel the rule goes to that machine's queue.
        shell.connectSource(server === "" ? cmd : "ssh -o BatchMode=yes -o ConnectTimeout=5 " + quote(server) + " " + quote(cmd));
    }

    function ownerName(o) {
        return o ? o : i18n("Unknown owner");
    }

    // How the owner of a worktree is known, for its tooltip.
    function ownerSource(lane) {
        switch (lane.ownerHow) {
        case "recorded":
            return i18n("heavy-build recorded the session on the job");
        case "folder":
            return i18n("the session works in this folder");
        case "mentions":
            return i18n("inferred: the session's transcripts name this worktree far more than any other session");
        case "siblings":
            return i18n("inferred from its sibling worktrees");
        case "guess":
            return i18n("a guess: several sessions name this worktree");
        }
        return i18n("no session found");
    }

    function inferred(lane) {
        return lane.ownerHow !== "recorded" && lane.ownerHow !== "folder";
    }

    // A lane's priority setting as a step: low -1, normal 0, high +1, critical +2.
    function prioStep(p) {
        if (!p)
            return 0;
        return {
            low: -1,
            normal: 0,
            high: 1,
            critical: 2
        }[p.prio] || 0;
    }

    // The rows of an open session: its worktrees, and under each open worktree its jobs,
    // grouped by subagent when heavy-build names one.
    function laneRows(lane, max) {
        const rows = [];
        if (lane.lanes) {
            for (const kid of lane.lanes) {
                // Keyed under the session, so a worktree named like its session opens on its own.
                const open = laneOpen(lane.name + "\u0000" + kid.name, 1);
                rows.push({
                    kind: "lane",
                    depth: 0,
                    lane: kid,
                    open: open
                });
                if (open)
                    jobRows(kid, 1, max, rows);
            }
            return rows;
        }
        jobRows(lane, 0, max, rows);
        return rows;
    }

    function jobRows(lane, base, max, rows) {
        const groups = {};
        const order = [];
        for (const j of lane.jobs || []) {
            const key = "\u0000" + (j.agent || "");
            if (!groups[key]) {
                groups[key] = [];
                order.push(key);
            }
            groups[key].push(j);
        }
        order.sort((a, b) => (a === "\u0000" ? -1 : b === "\u0000" ? 1 : a < b ? -1 : 1));
        let lastSession = null;
        let shown = 0;
        for (const key of order) {
            if (shown >= max)
                break;
            const [session, agent] = key.split("\u0000");
            let depth = base;
            if (session) {
                if (session !== lastSession)
                    rows.push({
                        kind: "group",
                        depth: base,
                        text: i18n("session %1", session)
                    });
                lastSession = session;
                depth += 1;
            }
            if (agent) {
                rows.push({
                    kind: "group",
                    depth: depth,
                    text: i18n("subagent %1", agent)
                });
                depth += 1;
            }
            for (const j of groups[key]) {
                if (shown >= max)
                    break;
                rows.push({
                    kind: "job",
                    depth: depth,
                    job: j
                });
                shown += 1;
            }
        }
        const total = lane.waiting + lane.running + lane.finished;
        if (total > shown)
            rows.push({
                kind: "more",
                depth: base,
                text: i18n("+ %1 more jobs", total - shown)
            });
    }

    Timer {
        interval: 5000
        running: true
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            root.load();
            // Also when queue.json stands still: a change must not lock the board for good.
            if (root.projPending !== null)
                root.checkPending();
        }
    }

    // Plasma style (panel) colours from buildqueue-fetch. Empty until the first fetch, and
    // then the app colour scheme is used.
    readonly property var style: localQ.theme || ({})
    readonly property bool styled: style.background !== undefined
    // The panel theme picked with panel-theme, shared with the Agenda widget. Its colours
    // replace the Plasma style ones; "plasma" (no colours) keeps the Plasma style.
    readonly property var pt: localQ.panelTheme || ({})
    readonly property bool themed: pt.window !== undefined
    readonly property color cardColor: themed ? pt.card : styled ? style.background : Kirigami.Theme.backgroundColor
    readonly property color inkColor: themed ? pt.text : styled ? style.text : Kirigami.Theme.textColor

    // Type scale, from the Plasma font so it follows the owner's font size. Shared with the
    // Agenda widget: docs/desktop-panels-style.md.
    readonly property real fs: Kirigami.Theme.defaultFont.pointSize * 1.08
    readonly property real fsRow: fs * 0.95
    readonly property real fsSmall: Kirigami.Theme.smallFont.pointSize

    // Data colours are the Plasma ones, a little less saturated so they sit calmly on the
    // dark cards. Text and chrome stay neutral: colour is for data only.
    function muted(c) {
        if (themed && !pt.mute)
            return c;
        return Qt.hsla(c.hslHue, c.hslSaturation * 0.78, Math.min(c.hslLightness, 0.6), 1);
    }

    function tint(amount) {
        return Kirigami.ColorUtils.tintWithAlpha(cardColor, inkColor, amount);
    }

    // A section title: body size, semi-bold, in the theme's title colour (a light tint of the
    // accent with the Plasma style).
    component Heading: PlasmaComponents.Label {
        font.pointSize: root.fs
        font.weight: Font.DemiBold
        color: root.themed ? root.pt.title : Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.highlightColor, "white", 0.35)
    }

    // Muted small text: labels, captions, axis text.
    component Small: PlasmaComponents.Label {
        font.pointSize: root.fsSmall
        opacity: 0.62
    }

    // Table text.
    component Cell: PlasmaComponents.Label {
        font.pointSize: root.fsRow
        elide: Text.ElideRight
    }

    // A column heading in a table.
    component Head: PlasmaComponents.Label {
        font.pointSize: root.fsSmall
        opacity: 0.5
        elide: Text.ElideRight
    }

    // A panel with a hairline border on the window background, with an optional title row.
    // Extra header items (a toggle, a legend, a note) go in `header`.
    component Card: Rectangle {
        id: card
        property string title: ""
        default property alias content: body.data
        property alias header: headerRow.data
        readonly property real pad: Kirigami.Units.smallSpacing * 2.5
        implicitHeight: col.implicitHeight + pad * 2
        implicitWidth: col.implicitWidth + pad * 2
        radius: 6
        color: root.themed ? root.pt.card : root.tint(0.045)
        border.width: 1
        border.color: root.themed ? root.pt.border : root.tint(0.11)
        ColumnLayout {
            id: col
            anchors.fill: parent
            anchors.margins: card.pad
            spacing: Kirigami.Units.smallSpacing
            RowLayout {
                id: headerRow
                visible: card.title !== ""
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing * 1.5
                Heading {
                    text: card.title
                }
            }
            ColumnLayout {
                id: body
                Layout.fillWidth: true
                Layout.fillHeight: true
                spacing: 1
            }
        }
    }

    // A row that lights up under the mouse and shows `tip` as a tooltip. `clickable` rows
    // light up more and show a hand cursor.
    component HoverRow: Rectangle {
        id: hoverRow
        default property alias content: row.data
        property alias spacing: row.spacing
        property string tip: ""
        property bool clickable: false
        property real minHeight: 0
        readonly property bool hovered: hover.hovered
        implicitHeight: Math.max(minHeight, row.implicitHeight + 2)
        implicitWidth: row.implicitWidth + 4
        radius: 3
        color: hover.hovered ? root.tint(clickable ? 0.11 : 0.065) : "transparent"
        Behavior on color {
            ColorAnimation {
                duration: Kirigami.Units.shortDuration
            }
        }
        HoverHandler {
            id: hover
            cursorShape: hoverRow.clickable ? Qt.PointingHandCursor : Qt.ArrowCursor
        }
        RowLayout {
            id: row
            anchors.fill: parent
            anchors.leftMargin: 3
            anchors.rightMargin: 3
            spacing: Kirigami.Units.smallSpacing * 1.5
        }
        PlasmaComponents.ToolTip.visible: hover.hovered && tip !== ""
        PlasmaComponents.ToolTip.text: tip
        PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
    }

    // A big number with a smaller suffix on the same baseline: "4" "of 9".
    component BigNumber: RowLayout {
        property string value: ""
        property real size: 1.7
        property string suffix: ""
        property color color: Kirigami.Theme.textColor
        spacing: Kirigami.Units.smallSpacing
        PlasmaComponents.Label {
            text: parent.value
            color: parent.color
            font.pointSize: root.fs * parent.size
            font.weight: Font.Bold
        }
        PlasmaComponents.Label {
            visible: text !== ""
            text: parent.suffix
            font.pointSize: root.fs * 1.1
            opacity: 0.6
            Layout.alignment: Qt.AlignBaseline
        }
    }

    // A row of cells across the given width, `used` of `total` filled.
    component CellMeter: Item {
        id: meter
        property int total: 0
        property int used: 0
        property color fill: Kirigami.Theme.positiveTextColor
        implicitHeight: Math.round(Kirigami.Units.gridUnit * 0.62)
        implicitWidth: Kirigami.Units.gridUnit * 3
        Row {
            anchors.fill: parent
            spacing: 3
            Repeater {
                model: Math.max(0, meter.total)
                delegate: Rectangle {
                    required property int index
                    width: Math.max(4, (meter.width - (meter.total - 1) * 3) / Math.max(1, meter.total))
                    height: meter.height
                    radius: 2
                    color: index < meter.used ? meter.fill : root.tint(0.1)
                }
            }
        }
    }

    // A thin bar `value` long on a scale of `max`, with a faint track behind it.
    component ValueBar: Rectangle {
        property real value: 0
        property real max: 1
        property color fill: Kirigami.Theme.textColor
        implicitHeight: 4
        radius: 2
        color: root.tint(0.08)
        Rectangle {
            height: parent.height
            radius: parent.radius
            width: parent.max > 0 ? Math.max(value > 0 ? 2 : 0, parent.width * Math.min(1, parent.value / parent.max)) : 0
            color: parent.fill
        }
    }

    // Segments side by side, each `[count, colour]`, scaled to `max` (default: their sum).
    component StackBar: Item {
        id: stack
        property var parts: []
        property real max: 0
        implicitHeight: 8
        readonly property real sum: parts.reduce((a, p) => a + p[0], 0)
        readonly property real scale: max > 0 ? max : sum
        Rectangle {
            anchors.fill: parent
            radius: 2
            color: root.tint(0.08)
        }
        Row {
            height: parent.height
            spacing: 1
            Repeater {
                model: stack.parts
                delegate: Rectangle {
                    required property var modelData
                    height: stack.height
                    visible: modelData[0] > 0
                    width: stack.scale > 0 ? Math.max(2, stack.width * modelData[0] / stack.scale - 1) : 0
                    radius: 1
                    color: modelData[1]
                }
            }
        }
    }

    // A legend dot.
    component Dot: Rectangle {
        property real size: Kirigami.Units.smallSpacing * 1.8
        implicitWidth: size
        implicitHeight: size
        radius: size / 2
    }

    // A sparkline of a lane's waiting count over the hour, one point a minute. The scale has a
    // floor of 4 jobs, so a lane that only ever has 1 waiting stays low and flat.
    component Spark: Canvas {
        property var values: []
        property color line: Kirigami.Theme.textColor
        implicitWidth: Kirigami.Units.gridUnit * 2.8
        implicitHeight: Kirigami.Units.gridUnit * 0.85
        readonly property string key: values.join(",")
        onKeyChanged: requestPaint()
        onWidthChanged: requestPaint()
        onPaint: {
            const ctx = getContext("2d");
            ctx.reset();
            const s = values;
            if (s.length < 2)
                return;
            const top = Math.max(4, ...s);
            const X = i => 1 + (width - 3) * i / (s.length - 1), Y = v => height - 1 - (height - 3) * v / top;
            ctx.beginPath();
            ctx.moveTo(X(0), height);
            for (let i = 0; i < s.length; i++)
                ctx.lineTo(X(i), Y(s[i]));
            ctx.lineTo(X(s.length - 1), height);
            ctx.closePath();
            ctx.fillStyle = Qt.rgba(line.r, line.g, line.b, 0.14);
            ctx.fill();
            ctx.beginPath();
            for (let i = 0; i < s.length; i++)
                i === 0 ? ctx.moveTo(X(i), Y(s[i])) : ctx.lineTo(X(i), Y(s[i]));
            ctx.strokeStyle = Qt.rgba(line.r, line.g, line.b, 0.85);
            ctx.lineWidth = 1.2;
            ctx.stroke();
            ctx.fillStyle = line;
            ctx.beginPath();
            ctx.arc(X(s.length - 1), Y(s[s.length - 1]), 1.6, 0, 2 * Math.PI);
            ctx.fill();
        }
    }

    // One arrow of a priority stepper.
    component StepArrow: Rectangle {
        id: arrow
        property string glyph: ""
        property string tip: ""
        property bool active: false
        signal clicked
        implicitWidth: Kirigami.Units.gridUnit * 0.85
        implicitHeight: Kirigami.Units.gridUnit
        radius: 3
        color: hover.hovered && active ? root.tint(tap.pressed ? 0.22 : 0.14) : "transparent"
        PlasmaComponents.Label {
            anchors.centerIn: parent
            text: arrow.glyph
            font.pointSize: root.fs
            font.weight: Font.DemiBold
            opacity: arrow.active ? (hover.hovered ? 1 : 0.75) : 0.22
        }
        HoverHandler {
            id: hover
            cursorShape: arrow.active ? Qt.PointingHandCursor : Qt.ForbiddenCursor
        }
        TapHandler {
            id: tap
            onTapped: if (arrow.active) arrow.clicked()
        }
        PlasmaComponents.ToolTip.visible: hover.hovered && tip !== ""
        PlasmaComponents.ToolTip.text: tip
        PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
    }

    // A session's build priority as one control: ‹ low ›, ‹ high ›. The arrows run
    // heavy-build-prio. A session with a rule gets the accent fill, since the owner chose that
    // value. Without a rule, or without `match` (no known owner), it is flat and shows a dash.
    component Stepper: Rectangle {
        id: stepper
        property var prio: null
        property string match: ""
        property bool editable: true
        readonly property int step: root.prioStep(prio)
        readonly property bool busy: root.prioBusy !== "" && root.prioBusy === match
        // While the project ranking decides alone, jobd does not read these rules.
        readonly property bool off: root.q.rankOnly === true
        readonly property bool ruled: !off && prio !== null && prio !== undefined
        readonly property bool can: !off && editable && match !== "" && root.q.prioTool && root.prioBusy === ""
        implicitWidth: Kirigami.Units.gridUnit * 4.6
        implicitHeight: Kirigami.Units.gridUnit * 1.05
        radius: 4
        color: ruled ? Kirigami.Theme.highlightColor : "transparent"
        RowLayout {
            anchors.fill: parent
            spacing: 0
            StepArrow {
                visible: stepper.editable && stepper.match !== ""
                glyph: "‹"
                active: stepper.can && stepper.step > -1 && stepper.step < 2
                tip: stepper.off ? root.rankDecides : !root.q.prioTool ? i18n("heavy-build-prio is not installed") : stepper.step >= 2 ? i18n("Critical comes from the machine's session list, not from here") : stepper.step <= -1 ? i18n("%1 is at low priority already", stepper.match) : i18n("Lower %1 to %2", stepper.match, stepper.step > 0 ? i18n("normal") : i18n("low"))
                onClicked: root.shiftPrio(stepper.match, stepper.prio, -1)
            }
            PlasmaComponents.Label {
                Layout.fillWidth: true
                horizontalAlignment: Text.AlignHCenter
                text: stepper.busy ? "…" : stepper.ruled ? stepper.prio.prio : "–"
                font.pointSize: root.fsSmall
                font.weight: stepper.ruled ? Font.DemiBold : Font.Normal
                color: stepper.ruled ? Kirigami.Theme.highlightedTextColor : Kirigami.Theme.textColor
                opacity: stepper.ruled ? 1 : 0.45
                HoverHandler {
                    id: valueHover
                }
                PlasmaComponents.ToolTip.visible: valueHover.hovered
                PlasmaComponents.ToolTip.text: stepper.off ? root.rankDecides : stepper.match === "" ? i18n("Jobs with no known owner have no session rule") : stepper.prio ? i18n("Priority %1 from rule \"%2\", set by %3", stepper.prio.prio, stepper.prio.rule, stepper.prio.by || "?") : i18n("Normal priority: no rule matches")
                PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
            }
            StepArrow {
                visible: stepper.editable && stepper.match !== ""
                glyph: "›"
                active: stepper.can && stepper.step < 1
                tip: stepper.off ? root.rankDecides : !root.q.prioTool ? i18n("heavy-build-prio is not installed") : stepper.step >= 1 ? i18n("%1 is at high priority already", stepper.match) : i18n("Raise %1 to %2", stepper.match, stepper.step < 0 ? i18n("normal") : i18n("high"))
                onClicked: root.shiftPrio(stepper.match, stepper.prio, 1)
            }
        }
    }

    fullRepresentation: Rectangle {
        id: view

        // Colours are worked out here, not on root, so they come from the Plasma style.
        readonly property color gateColor: root.gateState === "paused" ? Kirigami.Theme.negativeTextColor
            : root.gateState === "slowed" ? Kirigami.Theme.neutralTextColor
            : root.gateState === "open" ? Kirigami.Theme.positiveTextColor
            : Kirigami.Theme.disabledTextColor
        readonly property color runColor: root.muted(Kirigami.Theme.linkColor)
        readonly property color appColor: root.themed ? root.pt.extra : root.muted(Kirigami.Theme.highlightColor)
        readonly property color waitColor: root.muted(Kirigami.Theme.neutralTextColor)
        readonly property color okColor: root.muted(Kirigami.Theme.positiveTextColor)
        readonly property color failColor: root.muted(Kirigami.Theme.negativeTextColor)
        readonly property var causePalette: [waitColor, failColor, runColor, appColor, okColor, Kirigami.Theme.disabledTextColor]
        readonly property color faint: root.tint(0.08)
        readonly property color line: root.tint(0.11)

        // Table columns, shared by the header and the rows.
        readonly property real gu: Kirigami.Units.gridUnit
        readonly property real rowH: gu * 1.2

        function prioColor(p) {
            if (p === "critical")
                return Kirigami.Theme.negativeTextColor;
            if (p === "high")
                return Kirigami.Theme.neutralTextColor;
            if (p === "low")
                return Kirigami.Theme.disabledTextColor;
            return Kirigami.Theme.textColor;
        }

        function stateColor(s) {
            return s === "running" ? runColor : s === "waiting" ? waitColor : s === "ok" ? okColor : failColor;
        }

        // "20 · 2 · 1 · 3": waiting, running, ok and failed, each in its colour, zeros dim.
        function counts(r) {
            const part = (n, c) => n > 0 ? "<font color='" + c + "'>" + n + "</font>" : "<font color='" + Kirigami.Theme.disabledTextColor + "'>0</font>";
            return [part(r.waiting, waitColor), part(r.running, runColor), part(r.finished - r.failed, okColor), part(r.failed, failColor)].join(" · ");
        }

        // Where a wait of `s` seconds sits on the 1 min to 10 h log axis, from 0 to 1.
        function logPos(s) {
            const v = Math.log(Math.max(60, s) / 60) / Math.log(600);
            return Math.max(0, Math.min(1, v));
        }

        readonly property var causeList: (root.waiting.causes || []).slice(0, 3)
        readonly property var causeParts: (root.waiting.causes || []).map((c, i) => [c.count, causePalette[Math.min(i, causePalette.length - 1)]])
        readonly property real runMax: root.shownRunning.reduce((a, b) => Math.max(a, b.runtime), 60)
        readonly property real nextMax: root.nextJobs.reduce((a, j) => Math.max(a, j.waited), 60)
        readonly property real laneMax: root.projects.reduce((a, p) => Math.max(a, p.waiting + p.running + p.finished), 1)
        readonly property real queueMax: root.queueRows.reduce((a, j) => Math.max(a, j.age), 60)
        readonly property int finishedTotal: Object.values(root.velocity.finished || {}).reduce((a, n) => a + n, 0)
        readonly property real flowMax: Math.max(1, root.velocity.arrived || 0, root.velocity.started || 0, finishedTotal)

        Layout.minimumWidth: Kirigami.Units.gridUnit * 22
        Layout.minimumHeight: Kirigami.Units.gridUnit * 30
        Layout.preferredWidth: Kirigami.Units.gridUnit * 29
        Layout.preferredHeight: Kirigami.Units.gridUnit * 60

        Kirigami.Theme.inherit: !root.styled
        Kirigami.Theme.colorSet: Kirigami.Theme.Window
        Kirigami.Theme.backgroundColor: root.themed ? root.pt.card : root.styled ? root.style.background : undefined
        Kirigami.Theme.alternateBackgroundColor: root.themed ? root.pt.band : root.styled ? root.style.alternate : undefined
        Kirigami.Theme.textColor: root.themed ? root.pt.text : root.styled ? root.style.text : undefined
        Kirigami.Theme.disabledTextColor: root.themed ? root.pt.muted : root.styled ? root.style.inactive : undefined
        Kirigami.Theme.negativeTextColor: root.themed ? root.pt.negative : root.styled ? root.style.negative : undefined
        Kirigami.Theme.neutralTextColor: root.themed ? root.pt.warning : root.styled ? root.style.neutral : undefined
        Kirigami.Theme.positiveTextColor: root.themed ? root.pt.positive : root.styled ? root.style.positive : undefined
        Kirigami.Theme.highlightColor: root.themed ? root.pt.accent : root.styled ? root.style.accent : undefined
        Kirigami.Theme.linkColor: root.themed ? root.pt.info : undefined
        Kirigami.Theme.highlightedTextColor: root.themed ? root.pt.onAccent : root.styled ? root.style.accentText : undefined
        // The window sits a step darker than the cards, so the cards lift off it.
        color: root.themed ? root.pt.window : Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.backgroundColor, "black", 0.18)

        // The page scrolls when the cards need more height than the window has (four
        // machines, a two-line banner and a full Next card), so nothing is drawn on top of
        // anything else. While it fits, the Sessions card takes the spare room.
        Flickable {
            id: page
            anchors.fill: parent
            anchors.margins: Kirigami.Units.largeSpacing * 1.25
            contentWidth: width
            contentHeight: pageColumn.height
            interactive: contentHeight > height
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            PlasmaComponents.ScrollBar.vertical: PlasmaComponents.ScrollBar {
                id: pageBar
                policy: page.interactive ? PlasmaComponents.ScrollBar.AsNeeded : PlasmaComponents.ScrollBar.AlwaysOff
            }

        ColumnLayout {
            id: pageColumn
            // Leaves room for the scroll bar, so it never covers the right-hand numbers.
            width: page.width - (page.interactive ? pageBar.width + Kirigami.Units.smallSpacing : 0)
            height: Math.max(page.height, implicitHeight)
            spacing: Kirigami.Units.largeSpacing

            // Header: title, how fresh the data is, and any problem.
            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing * 1.5
                PlasmaComponents.Label {
                    text: i18n("Build Queue")
                    font.pointSize: root.fs * 1.4
                    font.weight: Font.Bold
                }
                // Queue or Projects: the same tab look as the Sessions card's list modes.
                Repeater {
                    model: [["queue", i18n("Queue"), i18n("Jobs, the gate and the sessions")], ["projects", i18n("Projects"), i18n("Compute projects: the board and the ranking that decides which jobs start first")]]
                    delegate: HoverRow {
                        id: pageTab
                        required property var modelData
                        readonly property bool on: root.pageMode === modelData[0]
                        clickable: !on
                        tip: modelData[2]
                        color: on ? root.tint(0.14) : hovered ? root.tint(0.08) : "transparent"
                        border.width: 1
                        border.color: on ? root.tint(0.24) : root.tint(0.12)
                        TapHandler {
                            onTapped: root.pageMode = pageTab.modelData[0]
                        }
                        PlasmaComponents.Label {
                            Layout.leftMargin: Kirigami.Units.smallSpacing
                            Layout.rightMargin: Kirigami.Units.smallSpacing
                            text: pageTab.modelData[1]
                            font.pointSize: root.fsSmall
                            opacity: pageTab.on ? 1 : 0.65
                        }
                    }
                }
                // Work only, or everything. The same setting drives the Herdr sidebar.
                HoverRow {
                    id: scopeTab
                    clickable: true
                    tip: (root.showPersonal ? i18n("Personal projects are shown. Click to hide them.") : i18n("Personal projects are hidden: %1 on this page. Click to show them.", root.scopeHidden)) + "\n" + i18n("This only changes what you see. Their jobs run as before, and the totals count them.")
                    color: root.showPersonal ? root.tint(0.14) : hovered ? root.tint(0.08) : "transparent"
                    border.width: 1
                    border.color: root.showPersonal ? root.tint(0.24) : root.tint(0.12)
                    TapHandler {
                        onTapped: root.setScope(root.showPersonal ? "work" : "all")
                    }
                    PlasmaComponents.Label {
                        Layout.leftMargin: Kirigami.Units.smallSpacing
                        Layout.rightMargin: Kirigami.Units.smallSpacing
                        text: root.showPersonal ? i18n("All") : i18n("Work")
                        font.pointSize: root.fsSmall
                        opacity: root.showPersonal ? 1 : 0.65
                    }
                }
                // One button per machine; a click shows that machine's panel. The shown one is
                // pressed, in accent text while it is another machine's.
                RowLayout {
                    id: serverTabs
                    visible: root.queueShown && (root.servers.length > 0 || root.server !== "" || root.workers.length > 0)
                    spacing: 0
                    Repeater {
                        model: [{
                                host: "",
                                fresh: true
                            }].concat(root.servers)
                        PlasmaComponents.ToolButton {
                            required property var modelData
                            readonly property bool shown: modelData.host === root.server && root.worker === ""
                            icon.name: modelData.host === "" ? "computer" : ""
                            text: root.serverLabel(modelData.host)
                            font.pointSize: root.fs
                            font.weight: shown ? Font.DemiBold : Font.Normal
                            checked: shown
                            opacity: modelData.fresh || shown ? 1 : 0.55
                            palette.buttonText: shown && modelData.host !== "" ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
                            onClicked: root.showServer(modelData.host)
                            PlasmaComponents.ToolTip.visible: hovered
                            PlasmaComponents.ToolTip.text: modelData.host === "" ? i18n("%1's queue. This is the computer you are at.", root.serverLabel("") === (root.localQ.machine || {}).name ? root.serverLabel("") : root.serverLabel("") + " (" + (root.localQ.machine || {}).name + ")") : (modelData.fresh ? i18n("%1's queue, read over ssh. Priority changes go to %1.", modelData.host) : i18n("No data from %1 yet.", modelData.host))
                            PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                        }
                    }
                    Repeater {
                        model: root.workers
                        PlasmaComponents.ToolButton {
                            required property var modelData
                            readonly property bool shown: modelData.name === root.worker
                            text: modelData.name
                            font.pointSize: root.fs
                            font.weight: shown ? Font.DemiBold : Font.Normal
                            checked: shown
                            palette.buttonText: shown ? Kirigami.Theme.highlightColor : Kirigami.Theme.textColor
                            onClicked: root.showWorker(modelData.name)
                            PlasmaComponents.ToolTip.visible: hovered
                            PlasmaComponents.ToolTip.text: modelData.notRouted ? i18n("%1: %2 This shows its fleet sampler numbers.", modelData.name, modelData.why || "") : i18n("Job system worker %1, from job status on %2. It runs no Build Queue, so this shows its machine row only.", modelData.name, root.serverLabel(""))
                            PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                        }
                    }
                }
                Small {
                    visible: root.q.updated > 0
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    horizontalAlignment: Text.AlignRight
                    elide: Text.ElideLeft
                    text: root.stale ? i18n("No update for %1", root.dur((root.now - root.fetched) / 1000)) : i18n("Updated %1 ago", root.dur(Math.max(0, root.now - root.q.updated) / 1000))
                }
                Item {
                    visible: root.q.updated <= 0
                    Layout.fillWidth: true
                }
                Dot {
                    visible: root.q.updated > 0
                    color: root.stale || root.problem !== "" ? Kirigami.Theme.neutralTextColor : view.okColor
                }
                PlasmaComponents.ToolButton {
                    id: themeButton
                    visible: (root.pt.names || []).length > 0
                    icon.name: "color-management"
                    display: PlasmaComponents.AbstractButton.IconOnly
                    text: i18n("Theme")
                    implicitWidth: Kirigami.Units.iconSizes.small + Kirigami.Units.smallSpacing * 2
                    implicitHeight: implicitWidth
                    onClicked: themeMenu.open()
                    PlasmaComponents.ToolTip.visible: hovered && !themeMenu.visible
                    PlasmaComponents.ToolTip.text: i18n("Panel theme: %1", root.pt.label || root.pt.name || "")
                    PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                    PlasmaComponents.Menu {
                        id: themeMenu
                        y: themeButton.height
                        Repeater {
                            model: root.pt.names || []
                            PlasmaComponents.MenuItem {
                                required property var modelData
                                text: modelData[1]
                                checkable: true
                                checked: modelData[0] === root.pt.name
                                onTriggered: root.setTheme(modelData[0])
                            }
                        }
                    }
                }
                Kirigami.Icon {
                    visible: root.problem !== ""
                    source: "data-warning"
                    implicitWidth: Kirigami.Units.iconSizes.small
                    implicitHeight: implicitWidth
                    HoverHandler {
                        id: errHover
                    }
                    PlasmaComponents.ToolTip.visible: errHover.hovered
                    PlasmaComponents.ToolTip.text: root.problem
                }
            }

            // The gate: one banner with the state and why.
            Rectangle {
                Layout.fillWidth: true
                visible: root.queueShown && root.worker === ""
                Layout.topMargin: -Kirigami.Units.smallSpacing
                implicitHeight: banner.implicitHeight + Kirigami.Units.smallSpacing * 3
                radius: 6
                color: Kirigami.ColorUtils.tintWithAlpha(Kirigami.Theme.backgroundColor, view.gateColor, 0.08)
                clip: true
                // The state bar on the left edge.
                Rectangle {
                    width: 3
                    height: parent.height
                    color: view.gateColor
                }
                RowLayout {
                    id: banner
                    anchors.fill: parent
                    anchors.leftMargin: Kirigami.Units.smallSpacing * 2 + 3
                    anchors.rightMargin: Kirigami.Units.smallSpacing * 2
                    spacing: Kirigami.Units.smallSpacing * 2.5
                    RowLayout {
                            id: gateRow
                            spacing: Kirigami.Units.smallSpacing
                            Kirigami.Icon {
                                source: root.gateState === "paused" ? "media-playback-pause-symbolic" : root.gateState === "slowed" ? "media-seek-forward-symbolic" : "media-playback-start-symbolic"
                                isMask: true
                                color: view.gateColor
                                implicitWidth: Kirigami.Units.iconSizes.small
                                implicitHeight: implicitWidth
                            }
                            PlasmaComponents.Label {
                                text: root.gateState === "paused" ? i18n("PAUSED") : root.gateState === "slowed" ? i18n("SLOWED") : root.gateState === "open" ? i18n("OPEN") : i18n("UNKNOWN")
                                color: view.gateColor
                                font.pointSize: root.fs
                                font.weight: Font.Bold
                            }
                    }
                    PlasmaComponents.Label {
                        Layout.fillWidth: true
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                        font.pointSize: root.fsRow
                        text: {
                            if (root.jobdPaused)
                                return i18n("jobd starts no jobs now. The first job in line waits: %1", root.headWait.text);
                            const since = root.gate.since ? Qt.formatTime(new Date(root.gate.since * 1000), "HH:mm") : "";
                            const what = root.gate.state === "paused" ? i18n("Only high and critical jobs start.")
                                : root.gate.state === "slowed" ? i18n("One new job at a time.")
                                : root.gate.state === "open" ? i18n("Jobs start when they fit.") : "";
                            return since && root.gate.state !== "open" ? i18n("Since %1: %2. %3", since, root.gate.reason || "", what) : what;
                        }
                    }
                }
            }
            PlasmaComponents.Label {
                Layout.fillWidth: true
                visible: root.problem !== ""
                text: root.problem
                color: Kirigami.Theme.negativeTextColor
                wrapMode: Text.Wrap
            }

            // The key numbers, each on its visual, in one card split by hairlines.
            Card {
                Layout.fillWidth: true
                visible: root.queueShown && root.worker === ""
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.largeSpacing

                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: view.gu * 4.6
                        Layout.alignment: Qt.AlignTop
                        spacing: 3
                        Small {
                            text: i18n("Running")
                        }
                        BigNumber {
                            value: root.countedRunning
                            suffix: i18n("of %1", root.slots.jobs || "?")
                        }
                        CellMeter {
                            Layout.fillWidth: true
                            total: root.slots.jobs || 0
                            used: root.countedRunning
                            fill: view.runColor
                        }
                        Small {
                            text: i18n("job slots in use")
                        }
                        // Jobs jobd flags idle run beside the slots; it does not count them.
                        Small {
                            visible: (root.slots.idle || 0) > 0
                            text: i18np("+ 1 idle job, not counted", "+ %1 idle jobs, not counted", root.slots.idle || 0)
                            opacity: 0.75
                        }
                    }
                    Rectangle {
                        implicitWidth: 1
                        Layout.fillHeight: true
                        color: view.line
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: view.gu * 3.6
                        Layout.alignment: Qt.AlignTop
                        spacing: 3
                        Small {
                            text: i18n("App runs")
                        }
                        BigNumber {
                            value: root.slots.appRunsUsed || 0
                            suffix: i18n("of %1", root.slots.appRuns || "?")
                        }
                        CellMeter {
                            Layout.fillWidth: true
                            total: root.slots.appRuns || 0
                            used: root.slots.appRunsUsed || 0
                            fill: view.appColor
                        }
                        Small {
                            text: i18n("in use")
                        }
                    }
                    Rectangle {
                        implicitWidth: 1
                        Layout.fillHeight: true
                        color: view.line
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: view.gu * 8
                        Layout.alignment: Qt.AlignTop
                        spacing: 3
                        Small {
                            text: i18n("Waiting")
                        }
                        BigNumber {
                            value: root.waiting.count
                        }
                        StackBar {
                            Layout.fillWidth: true
                            parts: view.causeParts
                        }
                        Repeater {
                            model: view.causeList.length
                            delegate: HoverRow {
                                required property int index
                                readonly property var modelData: view.causeList[index] || ({})
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
                                tip: modelData.example || ""
                                Dot {
                                    color: view.causePalette[Math.min(index, view.causePalette.length - 1)]
                                }
                                PlasmaComponents.Label {
                                    text: modelData.count
                                    font.pointSize: root.fsSmall
                                    font.weight: Font.DemiBold
                                }
                                Small {
                                    Layout.fillWidth: true
                                    text: root.causeLabel(modelData.kind)
                                    elide: Text.ElideRight
                                    opacity: 0.75
                                }
                            }
                        }
                    }
                    Rectangle {
                        implicitWidth: 1
                        Layout.fillHeight: true
                        color: view.line
                    }
                    ColumnLayout {
                        Layout.fillWidth: true
                        Layout.minimumWidth: 0
                        Layout.preferredWidth: view.gu * 6.4
                        Layout.alignment: Qt.AlignTop
                        spacing: 3
                        Small {
                            text: i18n("Oldest wait")
                        }
                        BigNumber {
                            value: root.waiting.count > 0 ? root.dur(root.waiting.oldest) : "–"
                            // Durations are long, so this one is a step smaller.
                            size: 1.45
                        }
                        // A log axis from 1 min to 10 h: median and slowest 10% of the jobs that
                        // started in the last hour, and the oldest job still waiting.
                        Item {
                            Layout.fillWidth: true
                            implicitHeight: view.gu * 1.5
                            Rectangle {
                                y: 4
                                width: parent.width
                                height: 4
                                radius: 2
                                color: view.faint
                            }
                            Repeater {
                                model: [60, 3600, 36000]
                                delegate: Rectangle {
                                    required property var modelData
                                    x: Math.round(parent.width * view.logPos(modelData))
                                    y: 9
                                    width: 1
                                    height: 3
                                    color: view.line
                                }
                            }
                            Repeater {
                                model: [[root.velocity.waitMedian, view.okColor, 4], [root.velocity.waitP90, view.waitColor, 4], [root.waiting.count > 0 ? root.waiting.oldest : null, view.failColor, 9]]
                                delegate: Rectangle {
                                    required property var modelData
                                    visible: modelData[0] !== null && modelData[0] !== undefined
                                    x: Math.max(0, Math.min(parent.width - width, parent.width * view.logPos(modelData[0] || 0) - width / 2))
                                    y: 6 - height / 2
                                    width: modelData[2]
                                    height: modelData[2] === 9 ? 9 : 12
                                    radius: width / 2
                                    color: modelData[1]
                                }
                            }
                            Repeater {
                                model: [[60, i18n("1 min")], [3600, i18n("1 h")], [36000, i18n("10 h")]]
                                delegate: Small {
                                    required property var modelData
                                    y: 12
                                    x: Math.max(0, Math.min(parent.width - width, parent.width * view.logPos(modelData[0]) - width / 2))
                                    text: modelData[1]
                                }
                            }
                        }
                        Repeater {
                            model: [[view.okColor, i18n("median %1", root.dur(root.velocity.waitMedian))], [view.waitColor, i18n("slowest 10% %1", root.dur(root.velocity.waitP90))]]
                            delegate: RowLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                spacing: Kirigami.Units.smallSpacing
                                Dot {
                                    color: modelData[0]
                                }
                                Small {
                                    Layout.fillWidth: true
                                    text: modelData[1]
                                    elide: Text.ElideRight
                                    opacity: 0.75
                                }
                            }
                        }
                    }
                }
            }

            // Queue length over the last hour, and the flow of jobs beside it. The row keeps
            // its natural height: the Sessions card takes the spare room.
            RowLayout {
                Layout.fillWidth: true
                Layout.fillHeight: false
                visible: root.queueShown && root.worker === ""
                spacing: Kirigami.Units.largeSpacing

                Card {
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    title: i18n("Queue, last hour")
                    header: [
                        Item {
                            Layout.fillWidth: true
                        },
                        Small {
                            readonly property int t: root.velocity.trend || 0
                            visible: root.velocity.trend !== null && root.velocity.trend !== undefined
                            text: t > 0 ? i18n("▲ %1 in %2 min", t, root.velocity.trendMinutes) : t < 0 ? i18n("▼ %1 in %2 min", -t, root.velocity.trendMinutes) : i18n("steady")
                            opacity: 0.8
                        }
                    ]
                    Canvas {
                        id: chart
                        Layout.fillWidth: true
                        Layout.fillHeight: true
                        implicitHeight: view.gu * 4.6
                        readonly property var points: root.history
                        readonly property color line: view.waitColor
                        readonly property color grid: root.tint(0.09)
                        readonly property color text: Kirigami.Theme.disabledTextColor
                        readonly property color slow: Kirigami.Theme.neutralTextColor
                        readonly property color pause: Kirigami.Theme.negativeTextColor
                        readonly property string key: points.length ? points.length + ":" + points[points.length - 1][0] : ""
                        onKeyChanged: requestPaint()
                        onWidthChanged: requestPaint()
                        onHeightChanged: requestPaint()
                        onPaint: {
                            const ctx = getContext("2d");
                            ctx.reset();
                            const pts = points;
                            if (pts.length < 2)
                                return;
                            const fontPx = 10;
                            ctx.font = fontPx + "px sans-serif";
                            const t1 = pts[pts.length - 1][0], t0 = t1 - 3600;
                            const raw = Math.max(10, ...pts.map(p => p[1]));
                            const stepN = raw > 100 ? 50 : raw > 40 ? 20 : 10;
                            const top = Math.ceil(raw / stepN) * stepN;
                            const L = ctx.measureText(String(top)).width + 6, T = 4, h = height - fontPx - 6, w = width;
                            const X = t => L + (w - L) * (t - t0) / 3600;
                            const Y = n => T + (h - T) * (1 - n / top);
                            // Gridlines and y labels.
                            ctx.textBaseline = "middle";
                            ctx.fillStyle = text;
                            for (let n = 0; n <= top; n += stepN) {
                                const y = Math.round(Y(n)) + 0.5;
                                ctx.strokeStyle = grid;
                                ctx.lineWidth = 1;
                                ctx.beginPath();
                                ctx.moveTo(L, y);
                                ctx.lineTo(w, y);
                                ctx.stroke();
                                const label = String(n);
                                ctx.fillText(label, L - 4 - ctx.measureText(label).width, y);
                            }
                            // Slowed and paused stretches: a ribbon along the bottom.
                            for (let i = 0; i < pts.length - 1; i++) {
                                const lvl = pts[i][2];
                                if (lvl === "slow" || lvl === "pause") {
                                    ctx.fillStyle = Qt.rgba((lvl === "pause" ? pause : slow).r, (lvl === "pause" ? pause : slow).g, (lvl === "pause" ? pause : slow).b, 0.75);
                                    ctx.fillRect(X(pts[i][0]), h - 3, X(pts[i + 1][0]) - X(pts[i][0]) + 0.5, 3);
                                }
                            }
                            // The queue: a faint area and a line.
                            ctx.beginPath();
                            ctx.moveTo(X(pts[0][0]), Y(0));
                            for (const p of pts)
                                ctx.lineTo(X(p[0]), Y(p[1]));
                            ctx.lineTo(X(t1), Y(0));
                            ctx.closePath();
                            ctx.fillStyle = Qt.rgba(line.r, line.g, line.b, 0.13);
                            ctx.fill();
                            ctx.beginPath();
                            for (let i = 0; i < pts.length; i++)
                                i === 0 ? ctx.moveTo(X(pts[i][0]), Y(pts[i][1])) : ctx.lineTo(X(pts[i][0]), Y(pts[i][1]));
                            ctx.strokeStyle = line;
                            ctx.lineWidth = 1.4;
                            ctx.stroke();
                            ctx.fillStyle = line;
                            ctx.beginPath();
                            ctx.arc(X(t1), Y(pts[pts.length - 1][1]), 2.2, 0, 2 * Math.PI);
                            ctx.fill();
                            // A dashed marker where the gate last changed, with its new state.
                            let at = -1;
                            for (let i = pts.length - 1; i > 0; i--)
                                if (pts[i][2] !== pts[i - 1][2]) {
                                    at = i;
                                    break;
                                }
                            if (at > 0 && (pts[at][2] === "slow" || pts[at][2] === "pause")) {
                                const c = pts[at][2] === "pause" ? pause : slow, x = Math.round(X(pts[at][0])) + 0.5;
                                ctx.strokeStyle = Qt.rgba(c.r, c.g, c.b, 0.7);
                                ctx.lineWidth = 1;
                                for (let y = T; y < h - 3; y += 5) {
                                    ctx.beginPath();
                                    ctx.moveTo(x, y);
                                    ctx.lineTo(x, Math.min(y + 2.5, h - 3));
                                    ctx.stroke();
                                }
                                const tag = (pts[at][2] === "pause" ? i18n("paused") : i18n("slowed")) + " " + Qt.formatTime(new Date(pts[at][0] * 1000), "HH:mm");
                                const tw = ctx.measureText(tag).width;
                                ctx.fillStyle = Qt.rgba(c.r, c.g, c.b, 0.95);
                                ctx.textBaseline = "bottom";
                                ctx.fillText(tag, x + tw + 4 < w ? x + 4 : x - tw - 4, h - 5);
                            }
                            // Time labels.
                            ctx.fillStyle = text;
                            ctx.textBaseline = "bottom";
                            const fmt = t => Qt.formatTime(new Date(t * 1000), "HH:mm");
                            ctx.fillText(fmt(t0), L, height);
                            const mid = fmt(t0 + 1800);
                            ctx.fillText(mid, X(t0 + 1800) - ctx.measureText(mid).width / 2, height);
                            const nowText = i18n("now %1", pts[pts.length - 1][1]);
                            ctx.fillText(nowText, w - ctx.measureText(nowText).width, height);
                        }
                    }
                }

                Card {
                    Layout.preferredWidth: view.gu * 10.5
                    Layout.fillHeight: true
                    title: i18n("Jobs, last hour")
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: Kirigami.Units.largeSpacing
                        Repeater {
                            model: [[i18n("arrived"), root.velocity.arrived || 0, view.waitColor], [i18n("started"), root.velocity.started || 0, view.runColor], [i18n("finished"), view.finishedTotal, view.okColor]]
                            delegate: ColumnLayout {
                                required property var modelData
                                Layout.fillWidth: true
                                Layout.preferredWidth: 1
                                spacing: 2
                                Small {
                                    text: modelData[0]
                                }
                                PlasmaComponents.Label {
                                    text: modelData[1]
                                    font.pointSize: root.fs * 1.3
                                    font.weight: Font.DemiBold
                                }
                                ValueBar {
                                    Layout.fillWidth: true
                                    value: modelData[1]
                                    max: view.flowMax
                                    fill: modelData[2]
                                }
                            }
                        }
                    }
                    StackBar {
                        Layout.fillWidth: true
                        Layout.topMargin: Kirigami.Units.smallSpacing * 1.5
                        readonly property var f: root.velocity.finished || {}
                        parts: [[f.ok || 0, view.okColor], [f.fail || 0, view.failColor], [view.finishedTotal - (f.ok || 0) - (f.fail || 0), view.waitColor]]
                    }
                    RowLayout {
                        spacing: Kirigami.Units.smallSpacing
                        readonly property var f: root.velocity.finished || {}
                        Dot {
                            color: view.okColor
                        }
                        Small {
                            text: i18n("%1 ok", parent.f.ok || 0)
                            opacity: 0.8
                        }
                        Dot {
                            Layout.leftMargin: Kirigami.Units.smallSpacing
                            color: view.failColor
                        }
                        Small {
                            text: i18n("%1 failed", parent.f.fail || 0)
                            opacity: 0.8
                        }
                    }
                    Item {
                        Layout.fillHeight: true
                    }
                }
            }

            // Running builds, longest first.
            Card {
                Layout.fillWidth: true
                visible: root.queueShown && root.worker === ""
                title: i18n("Running now")
                header: Small {
                    text: i18n("%1 of %2 slots", root.countedRunning, root.slots.jobs || "?") + ((root.slots.idle || 0) > 0 ? " " + i18np("+ 1 idle job jobd does not count", "+ %1 idle jobs jobd does not count", root.slots.idle) : "")
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing * 1.5
                    Item {
                        implicitWidth: Kirigami.Units.smallSpacing * 1.8
                    }
                    Head {
                        text: i18n("Project")
                        Layout.preferredWidth: view.gu * 5
                    }
                    Head {
                        text: i18n("Queue")
                        Layout.preferredWidth: view.gu * 2.2
                    }
                    Head {
                        text: i18n("Machine")
                        Layout.preferredWidth: view.gu * 3.6
                    }
                    Head {
                        text: i18n("Worktree")
                        Layout.fillWidth: true
                    }
                    Head {
                        text: i18n("Session")
                        Layout.preferredWidth: view.gu * 5
                    }
                    Head {
                        text: i18n("Priority")
                        Layout.preferredWidth: view.gu * 2.8
                    }
                    Head {
                        text: i18n("Running for")
                        Layout.preferredWidth: view.gu * 6.4
                        horizontalAlignment: Text.AlignRight
                    }
                }
                Repeater {
                    model: root.shownRunning.length
                    delegate: HoverRow {
                        id: runRow
                        required property int index
                        readonly property var job: root.shownRunning[index] || ({})
                        readonly property var own: root.queueRows[index] && root.queueRows[index].state === "running" ? root.queueRows[index] : ({})
                        Layout.fillWidth: true
                        minHeight: view.rowH
                        spacing: Kirigami.Units.smallSpacing * 1.5
                        // jobd flags it idle: it does not count against the job limit.
                        opacity: job.idle ? 0.5 : 1
                        tip: (job.jobProject ? i18n("Project %1", job.jobProject) + "\n" : "") + (job.idle ? i18n("Idle: jobd does not count it against the job limit.") + "\n" : "") + i18n("%1 in %2, %3 priority, running %4", job.cls, job.project, job.prio || "normal", root.dur(job.runtime)) + (own.owner !== undefined ? "\n" + i18n("Owner %1: %2", root.ownerName(own.owner), root.ownerSource(own)) : "") + (job.why ? "\n" + job.why : "") + "\n" + i18n("Queue: %1", job.queue === "jobd" ? "jobd" : "heavy-build") + "\n" + i18n("Runs on %1", root.jobMachine(job)) + (root.routeTip(job) ? "\n" + root.routeTip(job) : "")
                        Dot {
                            color: root.isAppRun(runRow.job) ? view.appColor : view.runColor
                        }
                        // jobd's compute project; the class (in the tooltip) when it has none.
                        Cell {
                            text: runRow.job.jobProject || runRow.job.cls || ""
                            font.italic: !runRow.job.jobProject
                            opacity: runRow.job.jobProject ? 1 : 0.6
                            Layout.preferredWidth: view.gu * 5
                        }
                        Cell {
                            text: root.queueName(runRow.job)
                            font.pointSize: root.fsSmall
                            opacity: runRow.job.queue === "jobd" ? 0.85 : 0.55
                            Layout.preferredWidth: view.gu * 2.2
                        }
                        // Another machine in bold; ↻ when an earlier try ran elsewhere.
                        Cell {
                            text: root.jobMachine(runRow.job) + ((runRow.job.tries || []).length > 0 ? " ↻" : "")
                            font.pointSize: root.fsSmall
                            font.weight: runRow.job.machine ? Font.DemiBold : Font.Normal
                            opacity: runRow.job.machine || (runRow.job.tries || []).length > 0 ? 1 : 0.55
                            Layout.preferredWidth: view.gu * 3.6
                        }
                        Cell {
                            text: runRow.job.project || ""
                            Layout.fillWidth: true
                            opacity: 0.85
                        }
                        Cell {
                            text: root.ownerName(runRow.own.owner) + (runRow.own.owner && root.inferred(runRow.own) ? " ≈" : "")
                            Layout.preferredWidth: view.gu * 5
                            opacity: runRow.own.owner ? 0.85 : 0.5
                            font.italic: !runRow.own.owner
                        }
                        Cell {
                            text: runRow.job.prio || i18n("normal")
                            Layout.preferredWidth: view.gu * 2.8
                            font.pointSize: root.fsSmall
                            color: view.prioColor(runRow.job.prio)
                            opacity: runRow.job.prio === "high" || runRow.job.prio === "critical" ? 1 : 0.55
                        }
                        ValueBar {
                            Layout.preferredWidth: view.gu * 2.6
                            value: runRow.job.runtime
                            max: view.runMax
                            fill: root.isAppRun(runRow.job) ? view.appColor : view.runColor
                        }
                        Cell {
                            text: root.dur(runRow.job.runtime)
                            horizontalAlignment: Text.AlignRight
                            Layout.preferredWidth: view.gu * 3.5
                        }
                    }
                }
                Small {
                    visible: root.shownRunning.length === 0
                    text: i18n("Nothing running")
                }
            }

            // Jobs jobd tried on more than one machine in the last day (a test that failed on
            // mizar and ran again on the office, a routed job the worker did not run), and the
            // test projects kept off mizar for 7 days. Hidden while both lists are empty.
            Card {
                Layout.fillWidth: true
                visible: root.queueShown && root.worker === "" && (root.tried.length > 0 || root.mizarLocal.length > 0)
                title: i18n("Tried on more than one machine")
                header: Small {
                    text: i18n("last 24 hours")
                }
                Repeater {
                    model: root.tried.length
                    delegate: ColumnLayout {
                        id: tryRow
                        required property int index
                        readonly property var t: root.tried[index] || ({})
                        Layout.fillWidth: true
                        spacing: 0
                        HoverRow {
                            Layout.fillWidth: true
                            minHeight: view.rowH
                            tip: i18n("jobd request %1", tryRow.t.id)
                            Dot {
                                color: tryRow.t.state === "running" ? view.runColor : tryRow.t.state === "waiting" ? view.waitColor : view.okColor
                            }
                            Cell {
                                text: tryRow.t.cmd || ""
                                Layout.preferredWidth: view.gu * 5
                            }
                            Cell {
                                text: tryRow.t.project || ""
                                Layout.fillWidth: true
                                opacity: 0.85
                            }
                            Small {
                                text: tryRow.t.state === "running" ? i18n("running") : tryRow.t.state === "waiting" ? i18n("waiting") : i18n("ended")
                            }
                        }
                        Repeater {
                            model: (tryRow.t.attempts || []).length
                            delegate: Small {
                                required property int index
                                Layout.leftMargin: view.gu * 0.9
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: (index + 1) + ". " + root.attemptText(tryRow.t.attempts[index])
                            }
                        }
                    }
                }
                Small {
                    visible: root.mizarLocal.length > 0
                    Layout.topMargin: root.tried.length > 0 ? Kirigami.Units.smallSpacing * 1.5 : 0
                    text: i18n("Kept off mizar: failed there, passed on the office")
                    font.weight: Font.DemiBold
                }
                Repeater {
                    model: root.mizarLocal.length
                    delegate: HoverRow {
                        id: markRow
                        required property int index
                        readonly property var mk: root.mizarLocal[index] || ({})
                        Layout.fillWidth: true
                        minHeight: view.rowH
                        tip: i18n("Repo %1, %2 %3. Its tests run on the office only until %4.", mk.repo, mk.kind, mk.target, root.clock(mk.until))
                        Cell {
                            text: markRow.mk.project || i18n("repo %1", markRow.mk.repo)
                            Layout.preferredWidth: view.gu * 6
                        }
                        Cell {
                            text: markRow.mk.target || ""
                            Layout.fillWidth: true
                            opacity: 0.85
                        }
                        Small {
                            text: i18n("until %1", root.clock(markRow.mk.until))
                        }
                    }
                }
            }

            // Every machine that runs jobs: this PC, then the job system's workers. CPU and
            // memory show the share builds use beside everything else.
            Card {
                Layout.fillWidth: true
                visible: root.queueShown && root.machines.length > 0
                title: i18n("Machines")
                header: [
                    Item {
                        Layout.fillWidth: true
                    },
                    Dot {
                        color: view.runColor
                    },
                    Small {
                        text: i18n("builds")
                    },
                    Dot {
                        color: root.tint(0.35)
                    },
                    Small {
                        text: i18n("everything else")
                    }
                ]
                // A worker tab of a host jobd sends no jobs to: say so first. The reason
                // comes from the fetcher (gated_rows); the numbers below are the sampler's.
                PlasmaComponents.Label {
                    readonly property var m: root.worker !== "" ? root.shownMachines.find(x => x.notRouted || x.notJobd) || null : null
                    visible: !!m
                    Layout.fillWidth: true
                    Layout.bottomMargin: Kirigami.Units.smallSpacing * 1.5
                    wrapMode: Text.Wrap
                    font.weight: Font.DemiBold
                    text: m ? (m.notRouted ? m.name + ": " + (m.why || "") : i18n("%1 is not a jobd worker.", m.name)) + "\n" + i18n("The numbers below come from the fleet sampler.") : ""
                }
                // job status has not answered for a while: say it, and why the last call failed.
                Small {
                    readonly property var r: root.q.remote || ({})
                    visible: !!r.workersStale
                    Layout.fillWidth: true
                    Layout.bottomMargin: Kirigami.Units.smallSpacing
                    wrapMode: Text.Wrap
                    color: view.waitColor
                    opacity: 1
                    text: (r.workersAt > 0 ? i18n("No answer from job status for %1.", root.dur(Math.max(0, root.now / 1000 - r.workersAt))) : i18n("No answer from job status yet.")) + (r.workersError ? " " + i18n("Last error: %1", r.workersError) : "")
                }
                // The fleet in one line, as pool-redesign's score.py counts it: CPU weighted by
                // threads and mean GPU use, without the office, over the last 2 h of samples.
                Small {
                    readonly property var s: ((root.localQ.fleet || {}).score) || null
                    visible: root.worker === "" && !!s
                    Layout.fillWidth: true
                    Layout.bottomMargin: Kirigami.Units.smallSpacing
                    wrapMode: Text.Wrap
                    text: s ? i18n("Fleet, last %1 h, office left out: CPU %2%, GPU %3%", s.hours, root.num(s.cpuPct), root.num(s.gpuPct)) + " · "
                        + (s.idle.length ? i18np("1 of %2 hosts under 20% CPU: %3", "%1 of %2 hosts under 20% CPU: %3", s.idle.length, s.hosts, s.idle.join(", ")) : i18n("no host under 20% CPU")) : ""
                }
                Repeater {
                    model: root.shownMachines.length
                    delegate: ColumnLayout {
                        id: mach
                        required property int index
                        readonly property var m: root.shownMachines[index] || ({})
                        readonly property bool away: !!(m.booked || m.frozen)
                        readonly property var jobs: root.allRemoteRunning.filter(j => m.workerName ? j.worker === m.workerName : !m.local && !m.peer && j.worker === m.name)
                        Layout.fillWidth: true
                        Layout.topMargin: index > 0 ? Kirigami.Units.smallSpacing * 1.5 : 0
                        spacing: 2
                        // A row made only of a stale sample is greyed out.
                        opacity: root.oldStatus(m) || (m.notRouted || m.notJobd) && root.sampleStale(m.sampleAt) ? 0.45 : 1
                        HoverRow {
                            Layout.fillWidth: true
                            minHeight: view.rowH
                            tip: root.machineTip(mach.m)
                            Dot {
                                color: mach.m.notJobd ? root.tint(0.35) : mach.away || mach.m.notRouted || (mach.m.peer && !mach.m.fresh) ? view.waitColor : (root.measured(mach.m) ? mach.m.running : 0) + mach.jobs.length > 0 ? view.runColor : view.okColor
                            }
                            Cell {
                                text: mach.m.local ? (root.q.name || root.serverLabel(root.server)) : mach.m.label || mach.m.name
                                font.weight: Font.DemiBold
                            }
                            Small {
                                text: root.machineState(mach.m)
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                            }
                            Cell {
                                visible: !mach.m.booked && !mach.m.notRouted && !mach.m.notJobd && mach.m.state !== "unreachable" && (!mach.m.peer || mach.m.fresh)
                                text: root.measured(mach.m) ? i18n("%1 running · %2 waiting", mach.m.running, mach.m.waiting) : i18n("%1 running · %2 done this hour", mach.jobs.length, (mach.m.ok || 0) + (mach.m.failed || 0))
                                font.pointSize: root.fsSmall
                            }
                        }
                        // CPU: cores busy, builds first. A worker reports only its load average.
                        RowLayout {
                            visible: !!mach.m.cpus && (typeof mach.m.load === "number" || typeof mach.m.coresBusy === "number" || typeof mach.m.cpuBusyPct === "number") && !mach.m.booked && (!mach.m.peer || mach.m.fresh)
                            Layout.fillWidth: true
                            Layout.leftMargin: view.gu * 0.9
                            spacing: Kirigami.Units.smallSpacing * 1.5
                            Small {
                                text: i18n("CPU")
                                Layout.preferredWidth: view.gu * 3.4
                            }
                            StackBar {
                                Layout.fillWidth: true
                                max: mach.m.cpus || 1
                                parts: root.cpuParts(mach.m)
                            }
                            Small {
                                text: root.cpuText(mach.m)
                                horizontalAlignment: Text.AlignRight
                                Layout.preferredWidth: view.gu * 7.5
                            }
                        }
                        RowLayout {
                            visible: !!mach.m.memTotalGib && !mach.m.booked && (!mach.m.peer || mach.m.fresh)
                            Layout.fillWidth: true
                            Layout.leftMargin: view.gu * 0.9
                            spacing: Kirigami.Units.smallSpacing * 1.5
                            Small {
                                text: i18n("Memory")
                                Layout.preferredWidth: view.gu * 3.4
                            }
                            StackBar {
                                Layout.fillWidth: true
                                max: mach.m.memTotalGib || 1
                                parts: root.memParts(mach.m)
                            }
                            Small {
                                text: i18n("%1 of %2 GiB", root.num(mach.m.memTotalGib - mach.m.memAvailGib), root.num(mach.m.memTotalGib))
                                horizontalAlignment: Text.AlignRight
                                Layout.preferredWidth: view.gu * 7.5
                            }
                        }
                        // A not routed worker: memory in use as a share, from the fleet sampler.
                        RowLayout {
                            visible: (!!mach.m.notRouted || !!mach.m.notJobd) && typeof mach.m.memAvailPct === "number"
                            Layout.fillWidth: true
                            Layout.leftMargin: view.gu * 0.9
                            spacing: Kirigami.Units.smallSpacing * 1.5
                            Small {
                                text: i18n("Memory")
                                Layout.preferredWidth: view.gu * 3.4
                            }
                            StackBar {
                                Layout.fillWidth: true
                                max: 100
                                parts: [[Math.max(0, 100 - (mach.m.memAvailPct || 0)), root.tint(0.35)]]
                            }
                            Small {
                                text: i18n("%1% in use", Math.round(100 - (mach.m.memAvailPct || 0)))
                                horizontalAlignment: Text.AlignRight
                                Layout.preferredWidth: view.gu * 7.5
                            }
                        }
                        // The GPU from the fleet sampler: use and memory, or why it has none.
                        // Greyed when the sample is stale.
                        RowLayout {
                            visible: !!mach.m.gpu && !mach.m.booked && (!mach.m.peer || mach.m.fresh)
                            opacity: root.sampleStale(mach.m.gpuSampleAt) ? 0.45 : 1
                            Layout.fillWidth: true
                            Layout.leftMargin: view.gu * 0.9
                            spacing: Kirigami.Units.smallSpacing * 1.5
                            Small {
                                text: i18n("GPU")
                                Layout.preferredWidth: view.gu * 3.4
                            }
                            StackBar {
                                visible: typeof mach.m.gpuUtil === "number"
                                Layout.fillWidth: true
                                max: 100
                                parts: [[mach.m.gpuUtil || 0, root.tint(0.35)]]
                            }
                            Small {
                                visible: typeof mach.m.gpuUtil === "number"
                                text: i18n("%1%", Math.round(mach.m.gpuUtil || 0)) + (typeof mach.m.gpuMemMib === "number" && mach.m.gpuMemTotalMib ? " · " + i18n("%1 of %2 GiB", root.num(mach.m.gpuMemMib / 1024), root.num(mach.m.gpuMemTotalMib / 1024)) : "")
                                horizontalAlignment: Text.AlignRight
                                Layout.preferredWidth: view.gu * 7.5
                            }
                            Small {
                                visible: typeof mach.m.gpuUtil !== "number"
                                Layout.fillWidth: true
                                elide: Text.ElideRight
                                text: mach.m.gpu === "restricted" ? i18n("present, but the sampler cannot read it") : i18n("%1, no reading", mach.m.gpu)
                                opacity: 0.75
                            }
                        }
                        // The jobs running on a worker.
                        Repeater {
                            model: mach.jobs.length
                            delegate: HoverRow {
                                id: remRow
                                required property int index
                                readonly property var job: mach.jobs[index] || ({})
                                Layout.fillWidth: true
                                Layout.leftMargin: view.gu * 0.9
                                minHeight: view.rowH
                                spacing: Kirigami.Units.smallSpacing * 1.5
                                tip: i18n("%1 in %2 on %3, running %4", job.cmd, job.project, job.worker, root.dur(job.age))
                                    + (job.routed === true ? "\n" + i18n("Routed by jobd for session %1", job.session || "?") : job.routed === false ? "\n" + i18n("A job run started by hand: no jobd request matches it") : "") + (job.owner !== undefined ? "\n" + i18n("Owner %1: %2", root.ownerName(job.owner), root.ownerSource(job)) : "")
                                Dot {
                                    color: view.runColor
                                }
                                Cell {
                                    text: remRow.job.cmd || ""
                                    Layout.preferredWidth: view.gu * 5
                                }
                                Cell {
                                    text: remRow.job.project || ""
                                    Layout.fillWidth: true
                                    opacity: 0.85
                                }
                                // The session of the jobd job routed here, or "manual job run" for
                                // a `job run --on` with no jobd request (its owner is in the tooltip).
                                Cell {
                                    readonly property bool known: remRow.job.routed !== undefined
                                    text: !known ? root.ownerName(remRow.job.owner) + (remRow.job.owner && root.inferred(remRow.job) ? " ≈" : "")
                                        : remRow.job.routed ? (remRow.job.session || i18n("jobd, no session")) : i18n("manual job run")
                                    Layout.preferredWidth: view.gu * 5
                                    opacity: known ? (remRow.job.routed && remRow.job.session ? 0.85 : 0.6) : remRow.job.owner ? 0.85 : 0.5
                                    font.italic: known ? !(remRow.job.routed && remRow.job.session) : !remRow.job.owner
                                }
                                Cell {
                                    text: root.dur(remRow.job.age)
                                    horizontalAlignment: Text.AlignRight
                                    Layout.preferredWidth: view.gu * 3.5
                                }
                            }
                        }
                    }
                }
                // Running on a worker the status call did not list.
                Repeater {
                    model: root.allRemoteRunning.filter(j => !root.machines.some(m => (m.workerName || (!m.local && !m.peer && m.name)) === j.worker)).length
                    delegate: Small {
                        required property int index
                        readonly property var job: root.allRemoteRunning.filter(j => !root.machines.some(m => (m.workerName || (!m.local && !m.peer && m.name)) === j.worker))[index] || ({})
                        text: i18n("%1 in %2 on %3, running %4", job.cmd, job.project, job.worker, root.dur(job.age))
                    }
                }
            }

            // The next jobs in queue order.
            Card {
                Layout.fillWidth: true
                visible: root.queueShown && root.worker === "" && root.nextJobs.length > 0
                title: i18n("Next in line")
                header: Small {
                    text: i18n("%1 of %2 waiting", root.nextJobs.length, root.waiting.count)
                }
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing * 1.5
                    Head {
                        text: "#"
                        Layout.preferredWidth: view.gu * 0.9
                        horizontalAlignment: Text.AlignRight
                    }
                    Head {
                        text: i18n("Session")
                        Layout.fillWidth: true
                    }
                    Head {
                        text: i18n("Worktree")
                        Layout.preferredWidth: view.gu * 5
                    }
                    Head {
                        text: i18n("Class")
                        Layout.preferredWidth: view.gu * 5
                    }
                    Head {
                        text: i18n("Queue")
                        Layout.preferredWidth: view.gu * 2.2
                    }
                    Head {
                        text: i18n("Waited")
                        Layout.preferredWidth: view.gu * 6.4
                        horizontalAlignment: Text.AlignRight
                    }
                }
                Repeater {
                    model: root.nextJobs.length
                    delegate: HoverRow {
                        id: nextRow
                        required property int index
                        readonly property var job: root.nextJobs[index] || ({})
                        readonly property bool urgent: job.prio === "critical" || job.prio === "high"
                        Layout.fillWidth: true
                        minHeight: view.rowH
                        spacing: Kirigami.Units.smallSpacing * 1.5
                        tip: i18n("%1 in %2, %3 priority\nOwner %4: %5\nWaited %6, %7\nRuns about %8", job.cls, job.project, job.prio, root.ownerName(job.owner), root.ownerSource(job), root.dur(job.waited), root.causeLabel(job.cause), root.dur(job.est)) + "\n" + i18n("Queue: %1", job.queue === "jobd" ? "jobd" : "heavy-build") + (root.remoteHint(job) ? "\n" + i18n("Could run on %1: job run --on %1 -- <command>", root.remoteTarget) : "")
                        Cell {
                            text: nextRow.index + 1
                            Layout.preferredWidth: view.gu * 0.9
                            horizontalAlignment: Text.AlignRight
                            opacity: 0.5
                        }
                        Cell {
                            text: root.ownerName(nextRow.job.owner) + (nextRow.job.owner && root.inferred(nextRow.job) ? " ≈" : "")
                            Layout.fillWidth: true
                            font.italic: !nextRow.job.owner
                            opacity: nextRow.job.owner ? 1 : 0.55
                        }
                        Cell {
                            text: nextRow.job.project || ""
                            Layout.preferredWidth: view.gu * 5
                            opacity: 0.85
                        }
                        Cell {
                            text: nextRow.job.cls || ""
                            Layout.preferredWidth: view.gu * 5
                            opacity: 0.85
                        }
                        Cell {
                            text: root.queueName(nextRow.job)
                            font.pointSize: root.fsSmall
                            opacity: nextRow.job.queue === "jobd" ? 0.85 : 0.55
                            Layout.preferredWidth: view.gu * 2.2
                        }
                        ValueBar {
                            visible: !root.remoteHint(nextRow.job)
                            Layout.preferredWidth: view.gu * 2.6
                            value: nextRow.job.waited
                            max: view.nextMax
                            fill: nextRow.urgent ? view.prioColor(nextRow.job.prio) : view.waitColor
                        }
                        Small {
                            // Could run on a remote worker: shown in the bar's place, so columns stay put.
                            visible: root.remoteHint(nextRow.job)
                            text: "→ " + root.remoteTarget
                            color: view.runColor
                            opacity: 1
                            elide: Text.ElideRight
                            Layout.preferredWidth: view.gu * 2.6
                        }
                        Cell {
                            text: root.dur(nextRow.job.waited)
                            horizontalAlignment: Text.AlignRight
                            Layout.preferredWidth: view.gu * 3.5
                        }
                    }
                }
            }

            // Sessions: by owning session (session, worktree, jobs), or every job in run order.
            Card {
                Layout.fillWidth: true
                Layout.fillHeight: true
                visible: root.queueShown && root.worker === ""
                title: i18n("Sessions")
                header: [
                    Repeater {
                        model: [["session", i18n("By session"), i18n("Jobs grouped by the session that owns them, then by worktree")], ["queue", i18n("Queue order"), i18n("Every job in the order heavy-build runs it")]]
                        delegate: HoverRow {
                            id: modeTab
                            required property var modelData
                            readonly property bool on: root.listMode === modelData[0]
                            clickable: !on
                            tip: modelData[2]
                            color: on ? root.tint(0.14) : hovered ? root.tint(0.08) : "transparent"
                            border.width: 1
                            border.color: on ? root.tint(0.24) : root.tint(0.12)
                            TapHandler {
                                onTapped: root.listMode = modelData[0]
                            }
                            PlasmaComponents.Label {
                                Layout.leftMargin: Kirigami.Units.smallSpacing
                                Layout.rightMargin: Kirigami.Units.smallSpacing
                                text: modelData[1]
                                font.pointSize: root.fsSmall
                                opacity: modeTab.on ? 1 : 0.65
                            }
                        }
                    },
                    Item {
                        Layout.fillWidth: true
                    },
                    Small {
                        visible: root.scopeHidden > 0
                        text: i18n("%1 personal hidden", root.scopeHidden)
                        TapHandler {
                            onTapped: root.setScope("all")
                        }
                    },
                    Repeater {
                        model: root.listMode === "session" ? [[i18n("waiting"), view.waitColor], [i18n("running"), view.runColor], [i18n("ok"), view.okColor], [i18n("failed"), view.failColor]] : []
                        delegate: RowLayout {
                            required property var modelData
                            spacing: 3
                            Rectangle {
                                implicitWidth: 7
                                implicitHeight: 7
                                radius: 1
                                color: modelData[1]
                            }
                            Small {
                                text: modelData[0]
                            }
                        }
                    }
                ]

                // By session.
                RowLayout {
                    visible: root.listMode === "session"
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing * 1.5
                    Head {
                        text: i18n("Session")
                        Layout.leftMargin: view.gu * 0.8 + Kirigami.Units.smallSpacing * 1.5 + 3
                        Layout.fillWidth: true
                    }
                    Head {
                        text: i18n("Jobs")
                        Layout.preferredWidth: view.gu * 4.2
                    }
                    Head {
                        text: i18n("This hour")
                        Layout.preferredWidth: view.gu * 4.2
                    }
                    Head {
                        text: i18n("Queue")
                        Layout.preferredWidth: view.gu * 2.8
                    }
                    Head {
                        text: i18n("Priority")
                        Layout.preferredWidth: view.gu * 4.6
                        horizontalAlignment: Text.AlignHCenter
                    }
                }
                ListView {
                    id: lanes
                    visible: root.listMode === "session"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumHeight: view.gu * 8
                    clip: true
                    model: root.projects.length
                    boundsBehavior: Flickable.StopAtBounds
                    delegate: ColumnLayout {
                        id: lane
                        required property int index
                        readonly property var modelData: root.projects[index] || ({ name: "", waiting: 0, running: 0, finished: 0, failed: 0, jobs: [], spark: [], lanes: [] })
                        readonly property bool open: root.laneOpen(modelData.name, index)
                        readonly property var rows: open ? root.laneRows(modelData, 8) : []
                        width: ListView.view.width
                        spacing: 0

                        HoverRow {
                            Layout.fillWidth: true
                            minHeight: view.rowH * 1.1
                            spacing: Kirigami.Units.smallSpacing * 1.5
                            // Only the name, counts, bar and sparkline open the session, so a
                            // click on the stepper never does.
                            HoverRow {
                                Layout.fillWidth: true
                                clickable: true
                                spacing: Kirigami.Units.smallSpacing * 1.5
                                tip: i18n("%1: %2 waiting, %3 running, %4 finished and %5 failed in the last hour, in %6 worktrees. Click to %7.", root.ownerName(lane.modelData.name), lane.modelData.waiting, lane.modelData.running, lane.modelData.finished, lane.modelData.failed, (lane.modelData.lanes || []).length, lane.open ? i18n("close") : i18n("show its worktrees"))
                                TapHandler {
                                    onTapped: root.toggleLane(lane.modelData.name, lane.index)
                                }
                                Kirigami.Icon {
                                    source: lane.open ? "go-down-symbolic" : "go-next-symbolic"
                                    implicitWidth: view.gu * 0.8
                                    implicitHeight: implicitWidth
                                    opacity: 0.7
                                }
                                PlasmaComponents.Label {
                                    Layout.fillWidth: true
                                    text: root.ownerName(lane.modelData.name) + (lane.modelData.name && !lane.modelData.ownerLive ? " " + i18n("(ended)") : "")
                                    font.weight: Font.DemiBold
                                    font.italic: !lane.modelData.name
                                    opacity: lane.modelData.name ? 1 : 0.6
                                    elide: Text.ElideRight
                                }
                                PlasmaComponents.Label {
                                    Layout.preferredWidth: view.gu * 4.2
                                    textFormat: Text.StyledText
                                    text: view.counts(lane.modelData)
                                    font.pointSize: root.fsSmall
                                }
                                StackBar {
                                    Layout.preferredWidth: view.gu * 4.2
                                    max: view.laneMax
                                    parts: [[lane.modelData.waiting, view.waitColor], [lane.modelData.running, view.runColor], [lane.modelData.finished - lane.modelData.failed, view.okColor], [lane.modelData.failed, view.failColor]]
                                }
                                Spark {
                                    Layout.preferredWidth: view.gu * 2.8
                                    values: lane.modelData.spark || []
                                    line: view.waitColor
                                }
                            }
                            Stepper {
                                prio: lane.modelData.prio
                                match: lane.modelData.name
                            }
                        }

                        // The open session's worktrees and jobs. The model is a count, so
                        // the rows are kept between refreshes and only their bindings update.
                        Repeater {
                            model: lane.rows.length
                            delegate: HoverRow {
                                id: sub
                                required property int index
                                readonly property var modelData: lane.rows[index] || ({ kind: "more", depth: 0, text: "" })
                                readonly property bool isLane: modelData.kind === "lane"
                                readonly property bool isJob: modelData.kind === "job"
                                readonly property var kid: isLane ? modelData.lane : ({})
                                Layout.fillWidth: true
                                minHeight: view.rowH
                                clickable: isLane
                                spacing: Kirigami.Units.smallSpacing * 1.5
                                tip: isLane ? i18n("%1: %2 waiting, %3 running, %4 finished and %5 failed in the last hour.\nOwner: %6.\nClick to %7.", kid.name, kid.waiting, kid.running, kid.finished, kid.failed, root.ownerSource(kid), modelData.open ? i18n("close") : i18n("show its jobs"))
                                    : isJob ? i18n("%1, %2 priority", modelData.job.cls, modelData.job.prio || "normal") + (modelData.job.agent ? "\n" + i18n("subagent %1", modelData.job.agent) : "") : ""
                                TapHandler {
                                    enabled: sub.isLane
                                    onTapped: root.toggleLane(lane.modelData.name + "\u0000" + sub.kid.name, 1)
                                }
                                // Tree line in the chevron column.
                                Item {
                                    implicitWidth: view.gu * 0.8
                                    Layout.fillHeight: true
                                    Rectangle {
                                        x: parent.width / 2
                                        width: 1
                                        height: parent.height
                                        color: view.line
                                    }
                                }
                                Item {
                                    implicitWidth: view.gu * 0.8 * sub.modelData.depth
                                }
                                Kirigami.Icon {
                                    visible: sub.isLane
                                    source: sub.isLane && sub.modelData.open ? "go-down-symbolic" : "go-next-symbolic"
                                    implicitWidth: view.gu * 0.65
                                    implicitHeight: implicitWidth
                                    opacity: 0.6
                                }
                                Dot {
                                    visible: sub.isJob
                                    color: sub.isJob ? view.stateColor(sub.modelData.job.state) : "transparent"
                                }
                                Cell {
                                    Layout.fillWidth: !sub.isJob
                                    Layout.preferredWidth: sub.isJob ? view.gu * 5 : -1
                                    text: sub.isLane ? sub.kid.name + (root.inferred(sub.kid) ? " ≈" : "") : sub.isJob ? sub.modelData.job.cls : (sub.modelData.text || "")
                                    font.pointSize: sub.isLane ? root.fsRow : root.fsSmall
                                    opacity: sub.isLane ? 0.95 : sub.modelData.kind === "more" ? 0.5 : 0.85
                                }
                                // A worktree: counts, bar, sparkline and its effective priority.
                                PlasmaComponents.Label {
                                    visible: sub.isLane
                                    Layout.preferredWidth: view.gu * 4.2
                                    textFormat: Text.StyledText
                                    text: sub.isLane ? view.counts(sub.kid) : ""
                                    font.pointSize: root.fsSmall
                                }
                                StackBar {
                                    visible: sub.isLane
                                    Layout.preferredWidth: view.gu * 4.2
                                    implicitHeight: 6
                                    max: view.laneMax
                                    parts: sub.isLane ? [[sub.kid.waiting, view.waitColor], [sub.kid.running, view.runColor], [sub.kid.finished - sub.kid.failed, view.okColor], [sub.kid.failed, view.failColor]] : []
                                }
                                Spark {
                                    visible: sub.isLane
                                    Layout.preferredWidth: view.gu * 2.8
                                    values: sub.isLane ? (sub.kid.spark || []) : []
                                    line: view.waitColor
                                }
                                Stepper {
                                    visible: sub.isLane
                                    prio: sub.isLane ? sub.kid.prio : null
                                    match: sub.isLane ? sub.kid.name : ""
                                    editable: false
                                    border.width: 0
                                    color: "transparent"
                                }
                                // A job: what it is doing.
                                Small {
                                    visible: sub.isJob
                                    Layout.fillWidth: true
                                    elide: Text.ElideRight
                                    opacity: 0.75
                                    text: {
                                        if (!sub.isJob)
                                            return "";
                                        const j = sub.modelData.job;
                                        if (j.state === "running")
                                            return i18n("running %1", root.dur(j.age));
                                        if (j.state === "waiting")
                                            return i18n("waiting #%1, %2, %3", j.pos, root.dur(j.age), root.causeLabel(j.cause));
                                        const at = Qt.formatTime(new Date(j.end * 1000), "HH:mm");
                                        return j.state === "ok" ? i18n("finished ok %1", at) : i18n("failed %1", at);
                                    }
                                }
                            }
                        }
                    }
                }

                // Queue order: running jobs, then every waiting job in heavy-build's order,
                // each with its owning session.
                RowLayout {
                    visible: root.listMode === "queue"
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing * 1.5
                    Head {
                        text: "#"
                        Layout.preferredWidth: view.gu * 1.1
                        horizontalAlignment: Text.AlignRight
                    }
                    Head {
                        text: i18n("Session")
                        Layout.preferredWidth: view.gu * 5.6
                    }
                    Head {
                        text: i18n("Worktree")
                        Layout.preferredWidth: view.gu * 5.6
                    }
                    Head {
                        text: i18n("Queue")
                        Layout.preferredWidth: view.gu * 2.2
                    }
                    Head {
                        text: i18n("Class")
                        Layout.fillWidth: true
                    }
                    Head {
                        text: i18n("Time")
                        Layout.preferredWidth: view.gu * 6.4
                        horizontalAlignment: Text.AlignRight
                    }
                }
                ListView {
                    visible: root.listMode === "queue"
                    Layout.fillWidth: true
                    Layout.fillHeight: true
                    Layout.minimumHeight: view.gu * 8
                    clip: true
                    model: root.queueRows.length
                    boundsBehavior: Flickable.StopAtBounds
                    delegate: HoverRow {
                        id: qrow
                        required property int index
                        readonly property var job: root.queueRows[index] || ({ state: "", project: "", cls: "", owner: "", age: 0 })
                        readonly property bool run: job.state === "running"
                        width: ListView.view.width
                        minHeight: view.rowH
                        spacing: Kirigami.Units.smallSpacing * 1.5
                        tip: i18n("%1 in %2, %3 priority\nOwner %4: %5", job.cls, job.project, job.prio || "normal", root.ownerName(job.owner), root.ownerSource(job)) + (run ? "\n" + i18n("Running %1", root.dur(job.age)) : "\n" + i18n("Waited %1, %2", root.dur(job.age), root.causeLabel(job.cause))) + "\n" + i18n("Queue: %1", job.queue === "jobd" ? "jobd" : "heavy-build") + (root.remoteHint(job) ? "\n" + i18n("Could run on %1: job run --on %1 -- <command>", root.remoteTarget) : "")
                        Cell {
                            text: qrow.run ? "▶" : qrow.job.pos
                            color: qrow.run ? view.runColor : Kirigami.Theme.textColor
                            opacity: qrow.run ? 1 : 0.5
                            font.pointSize: root.fsSmall
                            Layout.preferredWidth: view.gu * 1.1
                            horizontalAlignment: Text.AlignRight
                        }
                        Cell {
                            text: root.ownerName(qrow.job.owner) + (qrow.job.owner && root.inferred(qrow.job) ? " ≈" : "")
                            font.italic: !qrow.job.owner
                            opacity: qrow.job.owner ? 1 : 0.55
                            Layout.preferredWidth: view.gu * 5.6
                        }
                        Cell {
                            text: qrow.job.project
                            opacity: 0.85
                            Layout.preferredWidth: view.gu * 5.6
                        }
                        Cell {
                            text: root.queueName(qrow.job)
                            font.pointSize: root.fsSmall
                            opacity: qrow.job.queue === "jobd" ? 0.85 : 0.55
                            Layout.preferredWidth: view.gu * 2.2
                        }
                        Cell {
                            text: qrow.job.cls
                            opacity: 0.85
                            Layout.fillWidth: true
                        }
                        Cell {
                            visible: qrow.job.prio === "high" || qrow.job.prio === "critical" || qrow.job.prio === "low"
                            text: qrow.job.prio || ""
                            font.pointSize: root.fsSmall
                            color: view.prioColor(qrow.job.prio)
                        }
                        ValueBar {
                            visible: !root.remoteHint(qrow.job)
                            Layout.preferredWidth: view.gu * 2.6
                            value: qrow.job.age
                            max: view.queueMax
                            fill: qrow.run ? view.runColor : view.waitColor
                        }
                        Small {
                            // Could run on a remote worker: shown in the bar's place, so columns stay put.
                            visible: root.remoteHint(qrow.job)
                            text: "→ " + root.remoteTarget
                            color: view.runColor
                            opacity: 1
                            elide: Text.ElideRight
                            Layout.preferredWidth: view.gu * 2.6
                        }
                        Cell {
                            text: root.dur(qrow.job.age)
                            horizontalAlignment: Text.AlignRight
                            Layout.preferredWidth: view.gu * 3.5
                        }
                    }
                }
            }

            // Projects view. The ranking decides which project's jobs start first; a drop
            // runs `job project rank`. The board shows each project's column, its level and
            // its jobs on every machine; the menu on a card runs `job project set` or
            // `job project unrank`. The file is in the private life repo: nothing about the
            // projects is written into this widget.
            RowLayout {
                visible: !root.queueShown
                spacing: Kirigami.Units.smallSpacing
                Repeater {
                    model: [["list", i18n("List"), i18n("The ranking and the board")], ["world", i18n("World"), i18n("An experiment: each project as a building on a fixed plot of a map")]]
                    delegate: HoverRow {
                        id: projTab
                        required property var modelData
                        readonly property bool on: root.projectsMode === modelData[0]
                        clickable: !on
                        tip: modelData[2]
                        color: on ? root.tint(0.14) : hovered ? root.tint(0.08) : "transparent"
                        border.width: 1
                        border.color: on ? root.tint(0.24) : root.tint(0.12)
                        TapHandler {
                            onTapped: root.projectsMode = projTab.modelData[0]
                        }
                        PlasmaComponents.Label {
                            Layout.leftMargin: Kirigami.Units.smallSpacing
                            Layout.rightMargin: Kirigami.Units.smallSpacing
                            text: projTab.modelData[1]
                            font.pointSize: root.fsSmall
                            opacity: projTab.on ? 1 : 0.65
                        }
                    }
                }
            }
            PlasmaComponents.Label {
                visible: !root.queueShown && text !== ""
                Layout.fillWidth: true
                wrapMode: Text.Wrap
                font.pointSize: root.fsSmall
                color: Kirigami.Theme.negativeTextColor
                // The failed change, this machine's error, and each other machine's.
                text: [root.projError, root.board.error || ""].concat(root.boardMachines.filter(m => m !== (root.board.local || {}).machine && ((root.board.machineInfo || {})[m] || {}).error).map(m => m + ": " + root.board.machineInfo[m].error)).filter(t => t !== "").join("\n")
            }
            Card {
                Layout.fillWidth: true
                visible: root.projListShown
                title: i18n("Ranking")
                header: [
                    Item {
                        Layout.fillWidth: true
                    },
                    Small {
                        visible: root.scopeHidden > 0
                        text: i18n("%1 personal hidden", root.scopeHidden)
                        TapHandler {
                            onTapped: root.setScope("all")
                        }
                    },
                    Small {
                        text: i18n("Drag to reorder. The top project's jobs start first.")
                        elide: Text.ElideRight
                        Layout.minimumWidth: 0
                        Layout.maximumWidth: view.gu * 16
                    }
                ]
                ListView {
                    id: rankList
                    Layout.fillWidth: true
                    Layout.preferredHeight: contentHeight
                    interactive: false
                    model: rankModel
                    property int dragIndex: -1
                    property int dragFrom: -1
                    // Moves the dragged row to the row under the mouse.
                    function dragTo(y) {
                        const to = Math.max(0, Math.min(count - 1, Math.floor(y / Math.max(1, contentHeight / Math.max(1, count)))));
                        if (dragIndex >= 0 && to !== dragIndex) {
                            rankModel.move(dragIndex, to, 1);
                            dragIndex = to;
                        }
                    }
                    delegate: Rectangle {
                        id: rankRow
                        required property int index
                        required property string pid
                        readonly property var p: root.projectById(pid)
                        readonly property bool dragged: rankList.dragIndex === index
                        readonly property bool busy: root.projPending !== null && root.projPending.id === pid
                        width: rankList.width
                        implicitHeight: view.rowH * 1.2
                        radius: 3
                        color: dragged ? root.tint(0.16) : rankHover.hovered ? root.tint(0.065) : "transparent"
                        HoverHandler {
                            id: rankHover
                        }
                        RowLayout {
                            anchors.fill: parent
                            anchors.leftMargin: 2
                            anchors.rightMargin: 3
                            spacing: Kirigami.Units.smallSpacing * 1.5
                            // The drag handle.
                            Item {
                                Layout.preferredWidth: view.gu * 1.1
                                Layout.fillHeight: true
                                PlasmaComponents.Label {
                                    anchors.centerIn: parent
                                    text: "⠿"
                                    font.pointSize: root.fs
                                    opacity: root.projPending === null ? (grip.containsMouse || rankRow.dragged ? 1 : 0.5) : 0.2
                                }
                                MouseArea {
                                    id: grip
                                    anchors.fill: parent
                                    hoverEnabled: true
                                    preventStealing: true
                                    enabled: root.projPending === null
                                    cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                                    onPressed: {
                                        root.rankDragging = true;
                                        rankList.dragFrom = rankRow.index;
                                        rankList.dragIndex = rankRow.index;
                                    }
                                    onPositionChanged: mouse => {
                                        if (pressed)
                                            rankList.dragTo(mapToItem(rankList.contentItem, mouse.x, mouse.y).y);
                                    }
                                    onReleased: {
                                        const from = rankList.dragFrom, to = rankList.dragIndex, id = rankRow.pid;
                                        rankList.dragFrom = -1;
                                        rankList.dragIndex = -1;
                                        root.rankDragging = false;
                                        if (from >= 0 && to >= 0 && from !== to)
                                            root.dropProject(id, to);
                                    }
                                    onCanceled: {
                                        rankList.dragFrom = -1;
                                        rankList.dragIndex = -1;
                                        root.rankDragging = false;
                                        root.rankKey = "";
                                        root.syncRankModel();
                                    }
                                }
                            }
                            Cell {
                                // The real rank: hidden projects keep their numbers.
                                text: root.showPersonal || rankRow.p.rank === undefined ? rankRow.index + 1 : rankRow.p.rank
                                horizontalAlignment: Text.AlignRight
                                Layout.preferredWidth: view.gu * 1.2
                                opacity: 0.7
                            }
                            Cell {
                                text: rankRow.p.name || rankRow.pid
                                Layout.fillWidth: true
                                Layout.minimumWidth: view.gu * 4
                            }
                            Small {
                                visible: rankRow.busy
                                text: i18n("saving…")
                                color: view.waitColor
                                opacity: 1
                            }
                            Small {
                                text: rankRow.p.kind || ""
                                Layout.preferredWidth: view.gu * 3
                            }
                            Small {
                                text: (rankRow.p.column || "")
                                Layout.preferredWidth: view.gu * 2.8
                            }
                            Small {
                                text: root.boardMachines.map(m => m + " " + root.boardLevel(rankRow.p, m)).join("  ")
                                Layout.preferredWidth: view.gu * 8
                                elide: Text.ElideRight
                            }
                        }
                    }
                }
                Small {
                    visible: root.rankedProjects.length === 0
                    text: i18n("No ranked projects yet.")
                }
                // Unranked projects: proposed by agents, shown here until placed.
                PlasmaComponents.Label {
                    visible: root.shownUnranked.length > 0
                    Layout.topMargin: Kirigami.Units.smallSpacing * 2
                    text: i18n("Not ranked: jobs run at normal, unless another ranked project matches them")
                    Layout.fillWidth: true
                    wrapMode: Text.Wrap
                    font.pointSize: root.fsSmall
                    font.weight: Font.DemiBold
                    opacity: 0.8
                }
                Repeater {
                    model: root.shownUnranked
                    delegate: HoverRow {
                        id: unrankedRow
                        required property var modelData
                        readonly property bool busy: root.projPending !== null && root.projPending.id === modelData.id
                        Layout.fillWidth: true
                        minHeight: view.rowH * 1.2
                        Item {
                            Layout.preferredWidth: view.gu * 1.1 + view.gu * 1.2 + Kirigami.Units.smallSpacing * 1.5
                        }
                        Cell {
                            text: unrankedRow.modelData.name
                            Layout.fillWidth: true
                            Layout.minimumWidth: view.gu * 4
                        }
                        Small {
                            text: unrankedRow.busy ? i18n("saving…") : unrankedRow.modelData.kind
                        }
                        PlasmaComponents.ToolButton {
                            text: i18n("Rank last")
                            font.pointSize: root.fsSmall
                            enabled: root.projPending === null
                            onClicked: root.rankProject(unrankedRow.modelData.id, root.rankedProjects.length + 1)
                            PlasmaComponents.ToolTip.visible: hovered
                            PlasmaComponents.ToolTip.text: i18n("Put %1 at the bottom of the ranking, where jobs get a low level. Drag it up from there.", unrankedRow.modelData.name)
                            PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay
                        }
                    }
                }
            }
            Card {
                Layout.fillWidth: true
                visible: root.projListShown
                title: i18n("Board")
                header: [
                    Item {
                        Layout.fillWidth: true
                    },
                    Small {
                        text: i18n("%1 projects. Columns are labels: only the ranking and the machine rules decide which jobs start.", root.shownProjects.length)
                    }
                ]
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing * 1.5
                    Repeater {
                        model: [["idea", i18n("Idea")], ["active", i18n("Active")], ["blocked", i18n("Blocked")], ["done", i18n("Done")]]
                        delegate: ColumnLayout {
                            id: boardCol
                            required property var modelData
                            readonly property var items: root.shownProjects.filter(p => p.column === modelData[0]).sort((a, b) => (a.ranked ? a.rank : 1e6) - (b.ranked ? b.rank : 1e6))
                            Layout.fillWidth: true
                            Layout.preferredWidth: 1
                            Layout.alignment: Qt.AlignTop
                            spacing: Kirigami.Units.smallSpacing
                            Rectangle {
                                Layout.fillWidth: true
                                implicitHeight: colHead.implicitHeight + Kirigami.Units.smallSpacing
                                radius: 3
                                color: root.themed ? root.pt.band : root.tint(0.07)
                                RowLayout {
                                    id: colHead
                                    anchors.fill: parent
                                    anchors.leftMargin: Kirigami.Units.smallSpacing
                                    anchors.rightMargin: Kirigami.Units.smallSpacing
                                    PlasmaComponents.Label {
                                        text: boardCol.modelData[1]
                                        font.pointSize: root.fsSmall
                                        font.weight: Font.DemiBold
                                        Layout.fillWidth: true
                                        elide: Text.ElideRight
                                    }
                                    Small {
                                        text: boardCol.items.length
                                    }
                                }
                            }
                            Repeater {
                                model: boardCol.items
                                delegate: Rectangle {
                                    id: projCard
                                    required property var modelData
                                    readonly property var p: modelData
                                    readonly property bool busy: root.projPending !== null && root.projPending.id === p.id
                                    Layout.fillWidth: true
                                    implicitHeight: cardCol.implicitHeight + Kirigami.Units.smallSpacing * 2
                                    radius: 4
                                    color: cardHover.hovered ? root.tint(0.09) : root.tint(0.05)
                                    border.width: 1
                                    border.color: root.tint(0.11)
                                    opacity: busy ? 0.6 : 1
                                    HoverHandler {
                                        id: cardHover
                                    }
                                    ColumnLayout {
                                        id: cardCol
                                        anchors.left: parent.left
                                        anchors.right: parent.right
                                        anchors.top: parent.top
                                        anchors.margins: Kirigami.Units.smallSpacing
                                        spacing: 1
                                        RowLayout {
                                            Layout.fillWidth: true
                                            spacing: Kirigami.Units.smallSpacing
                                            Rectangle {
                                                Layout.alignment: Qt.AlignTop
                                                implicitWidth: badge.implicitWidth + Kirigami.Units.smallSpacing * 1.5
                                                implicitHeight: badge.implicitHeight
                                                radius: 3
                                                color: projCard.p.ranked ? root.tint(0.13) : "transparent"
                                                border.width: projCard.p.ranked ? 0 : 1
                                                border.color: view.waitColor
                                                PlasmaComponents.Label {
                                                    id: badge
                                                    anchors.centerIn: parent
                                                    text: projCard.p.ranked ? projCard.p.rank : i18n("unranked")
                                                    font.pointSize: root.fsSmall
                                                    color: projCard.p.ranked ? Kirigami.Theme.textColor : view.waitColor
                                                }
                                            }
                                            PlasmaComponents.Label {
                                                text: projCard.p.name
                                                font.pointSize: root.fsRow
                                                wrapMode: Text.Wrap
                                                Layout.fillWidth: true
                                            }
                                            PlasmaComponents.ToolButton {
                                                id: cardMenuButton
                                                Layout.alignment: Qt.AlignTop
                                                icon.name: "overflow-menu"
                                                display: PlasmaComponents.AbstractButton.IconOnly
                                                text: i18n("Move")
                                                enabled: root.projPending === null
                                                implicitWidth: Kirigami.Units.iconSizes.small + Kirigami.Units.smallSpacing
                                                implicitHeight: implicitWidth
                                                onClicked: cardMenu.open()
                                                ProjectMenu {
                                                    id: cardMenu
                                                    y: cardMenuButton.height
                                                    project: projCard.p
                                                    host: root
                                                }
                                            }
                                        }
                                        Small {
                                            text: [projCard.p.kind, projCard.p.release ? i18n("release") : "", projCard.busy ? i18n("saving…") : ""].filter(x => x).join(" · ")
                                            Layout.fillWidth: true
                                            wrapMode: Text.Wrap
                                        }
                                        Repeater {
                                            model: root.boardMachines
                                            delegate: PlasmaComponents.Label {
                                                required property var modelData
                                                readonly property var jobs: (projCard.p.jobsBy || {})[modelData] || ({
                                                        running: 0,
                                                        waiting: 0
                                                    })
                                                readonly property string level: root.boardLevel(projCard.p, modelData)
                                                Layout.fillWidth: true
                                                wrapMode: Text.Wrap
                                                font.pointSize: root.fsSmall
                                                textFormat: Text.StyledText
                                                text: modelData + ": " + level + (jobs.running > 0 ? ", <font color='" + view.runColor + "'>" + i18n("%1 running", jobs.running) + "</font>" : "") + (jobs.waiting > 0 ? ", <font color='" + view.waitColor + "'>" + i18n("%1 waiting", jobs.waiting) + "</font>" : "")
                                                opacity: jobs.running + jobs.waiting > 0 ? 1 : 0.62
                                            }
                                        }
                                        Small {
                                            visible: (projCard.p.note || "") !== ""
                                            text: projCard.p.note || ""
                                            Layout.fillWidth: true
                                            wrapMode: Text.Wrap
                                        }
                                    }
                                    PlasmaComponents.ToolTip.visible: cardHover.hovered && !cardMenu.visible
                                    PlasmaComponents.ToolTip.text: projCard.p.id + ((projCard.p.match || []).length ? "\n" + i18n("Matches: %1", projCard.p.match.join(", ")) : "") + "\n" + i18n("Machine rules: %1", Object.keys(projCard.p.machines || {}).map(m => m + " " + projCard.p.machines[m]).join(", ") || i18n("rank everywhere"))
                                    PlasmaComponents.ToolTip.delay: Kirigami.Units.toolTipDelay * 3
                                }
                            }
                            Small {
                                visible: boardCol.items.length === 0
                                text: i18n("None")
                            }
                        }
                    }
                }
            }
            Small {
                Layout.fillWidth: true
                visible: root.projListShown
                wrapMode: Text.Wrap
                text: i18n("Jobs in no project: %1", root.boardMachines.map(m => {
                    const u = (root.board.unsorted || {})[m] || {};
                    return i18n("%1 %2 running, %3 waiting", m, u.running || 0, u.waiting || 0);
                }).join("; ") || i18n("none"))
            }
            Small {
                Layout.fillWidth: true
                visible: root.projListShown && root.board.source === "file"
                wrapMode: Text.Wrap
                text: i18n("Levels and job counts are missing: the project list came from the file, because the job command did not answer (%1). Changes may fail.", root.board.fallback || "?")
            }
            Item {
                Layout.fillHeight: true
                visible: root.projListShown
            }
            // The World map. Loaded only while shown, so it costs nothing in List mode; if the
            // file fails to load, one line says so and the rest of the panel works on.
            Loader {
                id: worldLoader
                Layout.fillWidth: true
                Layout.fillHeight: true
                Layout.minimumHeight: view.gu * 24
                active: !root.queueShown && root.projectsMode === "world"
                visible: active && status === Loader.Ready
                source: "WorldView.qml"
                // The Loader is a focus scope: give the map the keyboard, so Tab steps along
                // its path at once.
                onLoaded: {
                    item.host = root;
                    item.forceActiveFocus();
                }
            }
            PlasmaComponents.Label {
                visible: worldLoader.active && worldLoader.status === Loader.Error
                Layout.fillWidth: true
                font.pointSize: root.fsSmall
                color: Kirigami.Theme.negativeTextColor
                text: i18n("The World view could not load. The plasmashell log has the reason.")
            }

            // A worker's tab has no Sessions card to take the spare room.
            Item {
                Layout.fillHeight: true
                visible: root.queueShown && root.worker !== ""
            }
            Small {
                Layout.fillWidth: true
                visible: root.queueShown && root.worker === ""
                text: i18n("Queue rules: %1", root.q.limits || "?")
                wrapMode: Text.Wrap
                maximumLineCount: 2
                elide: Text.ElideRight
            }
        }
        }
    }
}
