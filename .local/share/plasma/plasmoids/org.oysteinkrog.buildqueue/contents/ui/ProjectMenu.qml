// The menu on a project: move it to another board column, rank it last or take it out of
// the ranking. The board's cards and the World view both open this one menu.
// `host` is main.qml's root, which runs the `job project` commands.

import QtQuick
import org.kde.plasma.components as PlasmaComponents

PlasmaComponents.Menu {
    id: menu
    property var project: ({})
    property var host: null

    // Only one change at a time: main.qml drops a second one.
    readonly property bool ready: !!host && host.projPending === null

    // i18n comes from the Plasma engine; a plain test harness has none.
    function tr(text, arg) {
        return typeof i18n === "function" ? (arg === undefined ? i18n(text) : i18n(text, arg)) : text.replace("%1", arg);
    }

    Repeater {
        model: [["idea", menu.tr("Idea")], ["active", menu.tr("Active")], ["blocked", menu.tr("Blocked")], ["done", menu.tr("Done")]]
        PlasmaComponents.MenuItem {
            required property var modelData
            text: menu.tr("Move to %1", modelData[1])
            checkable: true
            checked: menu.project.column === modelData[0]
            // A project that has had jobs shows as active when it is saved as an idea.
            enabled: menu.ready && menu.project.column !== modelData[0] && !(modelData[0] === "idea" && menu.project.started === true)
            onTriggered: menu.host.setProjectColumn(menu.project.id, modelData[0])
        }
    }
    PlasmaComponents.MenuSeparator {}
    PlasmaComponents.MenuItem {
        enabled: menu.ready
        text: menu.project.ranked ? menu.tr("Remove from ranking (jobs then run at normal)") : menu.tr("Rank last")
        onTriggered: menu.project.ranked ? menu.host.unrankProject(menu.project.id) : menu.host.rankProject(menu.project.id, menu.host.rankedProjects.length + 1)
    }
}
