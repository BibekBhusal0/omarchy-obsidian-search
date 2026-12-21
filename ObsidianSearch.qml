import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "FuzzySearch.js" as FuzzySearch

Item {
  id: root

  property string omarchyPath: Quickshell.env("OMARCHY_PATH")
  property var shell: null
  property var manifest: null
  property bool opened: false
  property string filterText: ""
  property int selectedIndex: 0
  property bool cursorActive: false
  property var items: []
  property var allItems: []
  property string vaultName: ""
  property string vaultPathResolved: ""
  property string payloadVaultPath: ""
  property bool dailyEnabled: false
  property bool configReady: false
  property var pendingLaunch: []
  property bool hasPendingLaunch: false
  readonly property string searchScript: Qt.resolvedUrl("search.sh").toString().replace(/^file:\/\//, "")
  readonly property string ensureScript: Qt.resolvedUrl("ensure-note.sh").toString().replace(/^file:\/\//, "")
  readonly property string clipboardScript: Qt.resolvedUrl("read-clipboard").toString().replace(/^file:\/\//, "")

  // Shares the [menu] surface tokens so themes style it like the menu.
  property color background: Commons.Color.menu.background
  property color foreground: Commons.Color.menu.text
  property color border: Commons.Color.menu.border
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property color scrim: Commons.Color.menu.scrim
  property color selectedBackground: Commons.Color.menu.selectedBackground
  property color selectedText: Commons.Color.menu.selectedText
  readonly property int cornerRadius: Style.cornerRadius
  property string fontFamily: Style.font.menuFamily
  property int contentMargin: Style.spacing.panelPadding
  property int headerHeight: Math.max(Style.space(34), Style.font.title + Style.spacing.controlPaddingY * 2)
  property int contentSpacing: Style.spacing.md
  property int cardWidth: Math.min(Style.space(520), panel.width - Style.gapsOut * 2)
  property int rowHeight: Math.max(Style.space(44), Style.font.body + Style.spacing.rowPaddingX * 2)
  property int cardHeight: Math.min(contentMargin * 2 + headerHeight + contentSpacing + rowHeight * Math.min(root.items.length, 9) + Style.space(8), panel.height - Style.gapsOut * 2)
  property int searchSerial: 0
  property bool searchPending: false
  property int maxSearchBytes: 4194304
  property int searchTimeoutMs: 15000
  property int maxPasteBytes: 2048
  property int maxPasteChars: 512
  property int pasteTimeoutMs: 12000
  property int pasteSerial: 0

  function open(payloadJson) {
    var payload = ({});
    try {
      payload = JSON.parse(payloadJson || "{}");
    } catch (e) {
      payload = ({});
    }
    var nextVault = payload.vaultPath || payload.vault || payload.vaultName || "";
    root.payloadVaultPath = String(nextVault || "");
    root.pasteSerial += 1;
    root.opened = true;
    root.filterText = "";
    root.selectedIndex = 0;
    root.cursorActive = true;
    root.disarmPointer();
    root.loadConfig();
    root.filter();
    root.runSearch();
    Qt.callLater(function () {
      keyCatcher.forceActiveFocus();
    });
  }

  function close() {
    root.opened = false;
    root.pasteSerial += 1;
    if (pasteProc.running) {
      pasteWatchdog.stop();
      root.killProc(pasteProc);
    }
  }

  function toggle() {
    if (root.opened)
      root.close();
    else
      root.open("{}");
  }

  function expandHome(path) {
    var p = String(path || "");
    if (p === "~")
      return Quickshell.env("HOME");
    if (p.indexOf("~/") === 0)
      return Quickshell.env("HOME") + p.slice(1);
    return p;
  }

  function effectiveVaultPath() {
    if (root.payloadVaultPath)
      return root.expandHome(root.payloadVaultPath);
    return root.expandHome(root.cfg("vaultPath", ""));
  }

  function runSearch() {
    if (searchProc.running) {
      root.searchPending = true;
      return;
    }
    root.searchSerial += 1;
    searchProc.serial = root.searchSerial;
    searchProc.collected = "";
    searchProc.collectedBytes = 0;
    searchProc.overflowed = false;
    searchProc.timedOut = false;
    root.dailyEnabled = false;
    root.vaultName = "";
    root.vaultPathResolved = "";
    var args = [root.searchScript];
    var vaultPath = root.effectiveVaultPath();
    if (vaultPath)
      args.push(vaultPath);
    args.push("--show-daily=" + (root.cfgBool("showDailyNotes", true) ? "1" : "0"));
    args.push("--show-templates=" + (root.cfgBool("showTemplates", false) ? "1" : "0"));
    searchProc.command = args;
    searchWatchdog.restart();
    searchProc.running = true;
  }

  property var fileConfig: ({})
  function parseFileConfig(raw) {
    try {
      var parsed = JSON.parse(String(raw || ""));
      return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : ({});
    } catch (e) {
      return ({});
    }
  }
  function cfg(name, fallback) {
    var value = root.fileConfig ? root.fileConfig[name] : undefined;
    return value === undefined || value === null ? fallback : value;
  }
  function cfgBool(name, fallback) {
    var raw = root.cfg(name, "");
    if (raw === "")
      return fallback;
    if (raw === true)
      return true;
    if (raw === false)
      return false;
    var lowered = String(raw).toLowerCase();
    if (lowered === "true" || lowered === "1" || lowered === "yes")
      return true;
    if (lowered === "false" || lowered === "0" || lowered === "no")
      return false;
    return fallback;
  }
  property int maxConfigBytes: 65536
  property int configTimeoutMs: 5000
  readonly property string readScriptPath: Qt.resolvedUrl("read-config").toString().replace(/^file:\/\//, "")
  property string configRaw: ""
  property bool configApplied: false

  function loadConfig() {
    if (configProc.running)
      return;
    configProc.collected = "";
    configProc.collectedBytes = 0;
    configProc.overflowed = false;
    configProc.timedOut = false;
    configProc.command = [root.readScriptPath, Quickshell.env("HOME") + "/.config/omarchy/obsidian-search.json", String(root.maxConfigBytes)];
    configWatchdog.restart();
    configProc.running = true;
  }

  function applyConfig(ok, raw) {
    var next = ok ? String(raw || "") : "";
    if (next === root.configRaw && root.configApplied)
      return;
    root.configRaw = next;
    root.configApplied = true;
    root.fileConfig = root.parseFileConfig(next);
    root.configReady = true;
    root.onConfigChanged();
  }

  Timer {
    id: configWatchdog
    interval: root.configTimeoutMs
    repeat: false
    onTriggered: {
      if (configProc.running) {
        configProc.timedOut = true;
        configProc.collected = "";
        configProc.collectedBytes = 0;
        root.killProc(configProc);
      }
    }
  }

  Timer {
    id: configPoll
    interval: 10000
    repeat: true
    running: true
    onTriggered: root.loadConfig()
  }

  Process {
    id: configProc
    property string collected: ""
    property int collectedBytes: 0
    property bool overflowed: false
    property bool timedOut: false
    stdout: SplitParser {
      onRead: function (data) {
        if (configProc.overflowed || configProc.timedOut)
          return;
        var chunk = String(data + "\n");
        if (configProc.collectedBytes + chunk.length > root.maxConfigBytes) {
          configProc.overflowed = true;
          configProc.collected = "";
          configProc.collectedBytes = 0;
          root.killProc(configProc);
          return;
        }
        configProc.collected += chunk;
        configProc.collectedBytes += chunk.length;
      }
    }
    stderr: SplitParser {
      onRead: function (data) {
        if (configProc.overflowed || configProc.timedOut)
          return;
        configProc.collectedBytes += String(data + "\n").length;
        if (configProc.collectedBytes > root.maxConfigBytes) {
          configProc.overflowed = true;
          configProc.collected = "";
          configProc.collectedBytes = 0;
          root.killProc(configProc);
        }
      }
    }
    onExited: function (exitCode) {
      configWatchdog.stop();
      var ok = !configProc.overflowed && !configProc.timedOut && exitCode === 0;
      var output = String(configProc.collected);
      configProc.collected = "";
      configProc.collectedBytes = 0;
      configProc.overflowed = false;
      configProc.timedOut = false;
      root.applyConfig(ok, output);
    }
  }

  Component.onCompleted: root.loadConfig()

  // Re-lists with the new showDailyNotes/showTemplates flags once the config
  // arrives or changes, and prewarms the cache at shell startup so the first
  // open is instant. Cached rows stay visible until the fresh list lands.
  function onConfigChanged() {
    root.filter();
    root.runSearch();
  }

  function parseResults(raw) {
    var lines = String(raw || "").split("\n");
    var rows = [];
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i].trim();
      if (!line)
        continue;
      if (line.indexOf("#vault\t") === 0) {
        root.vaultName = line.slice("#vault\t".length);
        continue;
      }
      if (line.indexOf("#vaultpath\t") === 0) {
        root.vaultPathResolved = line.slice("#vaultpath\t".length).trim();
        continue;
      }
      if (line === "#daily" || line.indexOf("#daily\t") === 0) {
        root.dailyEnabled = true;
        continue;
      }
      var parts = line.split("\t");
      if (parts.length < 4)
        continue;
      var uri = parts[parts.length - 1];
      if (uri.indexOf("obsidian://") !== 0)
        continue;
      var path = parts[2];
      var kind = parts[1];
      var aliases = [];
      if (parts.length >= 5) {
        try {
          var parsed = JSON.parse(parts[3]);
          if (Array.isArray(parsed)) {
            for (var a = 0; a < parsed.length && aliases.length < 20; a++) {
              var alias = String(parsed[a] || "").replace(/\t/g, " ").trim().substring(0, 120);
              if (alias && aliases.indexOf(alias) === -1)
                aliases.push(alias);
            }
          }
        } catch (e) {}
      }
      var icon = "󰠮";
      if (kind === "Canvas")
        icon = "󰇞";
      else if (kind === "Base")
        icon = "";
      else if (kind === "Daily Note")
        icon = "";
      else if (kind === "Template")
        icon = "󱘒";
      var aliasText = aliases.join(", ").substring(0, 256);
      rows.push({
        "icon": icon,
        "label": parts[0],
        "detail": aliasText ? kind + " · " + aliasText : kind,
        "action": uri,
        "title": parts[0],
        "domain": path,
        "tags": aliases,
        "aliases": aliases,
        "link": uri,
        "kind": kind,
        "rel": path
      });
    }
    return rows;
  }

  // Client-side fuzzy ranking on every keystroke; no per-key process spawn.
  // With an empty query the first row pins today's daily note (open or
  // create); any other query keeps the previous behavior plus a create row.
  function filter() {
    var query = root.filterText.trim();
    var wantDaily = root.cfgBool("showDailyNotes", true);
    var wantTemplates = root.cfgBool("showTemplates", false);
    var shown = [];
    if (!query) {
      shown = root.allItems.slice();
      if (root.dailyEnabled)
        shown.unshift(root.dailyRow());
    } else {
      shown = FuzzySearch.search(root.filterText, root.allItems);
      if (root.matchesDaily(query))
        shown.unshift(root.dailyRow());
      var newRel = root.safeNewNoteRel(query);
      if (newRel) {
        var newName = root.safeNameFor(newRel);
        shown.push({
          "icon": "󱘒",
          "label": "Create new note - " + newName,
          "detail": "Create '" + newRel + "' in " + root.vaultName,
          "action": "obsidian://new?vault=" + encodeURIComponent(root.vaultName) + "&name=" + encodeURIComponent(newName),
          "title": newName,
          "domain": root.vaultName,
          "link": "",
          "kind": "New Note",
          "rel": newRel
        });
      }
    }
    shown = shown.filter(function (row) {
      if (row.kind === "Daily Note")
        return wantDaily;
      if (row.kind === "Template")
        return wantTemplates;
      return true;
    });
    root.items = shown;
    root.rebuildDisplay();
  }

  function matchesDaily(query) {
    if (!root.dailyEnabled)
      return false;
    var q = query.trim().toLowerCase();
    return q.indexOf("daily") !== -1 || q.indexOf("today") !== -1;
  }

  function dailyRow() {
    return {
      "icon": "",
      "label": "Today's daily note",
      "detail": "Open in " + root.vaultName,
      "action": "obsidian://daily?vault=" + encodeURIComponent(root.vaultName),
      "title": "Today's daily note",
      "domain": root.vaultName,
      "link": "",
      "kind": "Daily Pin",
      "rel": ""
    };
  }

  function rebuildDisplay() {
    displayModel.clear();
    for (var j = 0; j < root.items.length; j++)
      displayModel.append(root.items[j]);
    if (displayModel.count === 0)
      selectedIndex = 0;
    else if (selectedIndex >= displayModel.count)
      selectedIndex = displayModel.count - 1;
    else if (selectedIndex < 0)
      selectedIndex = 0;
    Qt.callLater(function () {
      if (displayModel.count > 0)
        resultList.positionViewAtIndex(root.selectedIndex, ListView.Contain);
    });
  }

  function select(delta) {
    if (displayModel.count === 0)
      return;
    root.disarmPointer();
    if (!cursorActive) {
      cursorActive = true;
      selectedIndex = delta < 0 ? displayModel.count - 1 : 0;
    } else {
      selectedIndex = (selectedIndex + delta + displayModel.count) % displayModel.count;
    }
    resultList.positionViewAtIndex(selectedIndex, ListView.Contain);
  }

  function setFilter(nextFilter) {
    root.filterText = nextFilter;
    root.selectedIndex = 0;
    root.cursorActive = true;
    root.disarmPointer();
    root.filter();
  }

  function pasteClipboard() {
    if (pasteProc.running)
      return;
    root.pasteSerial += 1;
    pasteProc.serial = root.pasteSerial;
    pasteProc.collected = "";
    pasteProc.collectedBytes = 0;
    pasteProc.stderrBytes = 0;
    pasteProc.overflowed = false;
    pasteProc.timedOut = false;
    pasteProc.command = [root.clipboardScript, String(root.maxPasteBytes)];
    pasteWatchdog.restart();
    pasteProc.running = true;
  }

  // Keep the first line, drop control characters and cap the length, so a
  // pasted note name behaves like typed text.
  function applyPaste(text) {
    if (!root.opened)
      return;
    var line = String(text || "").split(/\r?\n/)[0];
    line = line.replace(/[\u0000-\u001f\u007f]/g, "").trim().substring(0, root.maxPasteChars);
    if (line)
      root.setFilter(root.filterText + line);
  }

  function disarmPointer() {
    pointerGate.reset();
  }

  function selectFromPointer(index, item, mouse) {
    if (!pointerGate.moved(item, mouse))
      return;
    root.cursorActive = true;
    root.selectedIndex = index;
  }

  // Raw queries must never become paths. Subfolders ("a/b") stay allowed,
  // everything else that could escape the vault yields no create row.
  function isSafeRel(rel) {
    var s = String(rel || "");
    if (!s || s.length > 220 || s.charAt(0) === "/")
      return false;
    if (s.indexOf("\0") !== -1 || s.indexOf("\n") !== -1 || s.indexOf("\r") !== -1 || s.indexOf("\t") !== -1)
      return false;
    var parts = s.split("/");
    for (var i = 0; i < parts.length; i++) {
      var seg = parts[i];
      if (!seg || seg === "." || seg === ".." || seg.length > 100)
        return false;
    }
    return true;
  }

  function safeNewNoteRel(query) {
    var q = String(query || "").trim();
    if (!q || q.length > 200 || q.charAt(0) === "/")
      return "";
    var rel = q.slice(-3).toLowerCase() === ".md" ? q : q + ".md";
    return root.isSafeRel(rel) ? rel : "";
  }

  function safeNameFor(rel) {
    var s = String(rel || "");
    return s.slice(-3).toLowerCase() === ".md" ? s.slice(0, -3) : s;
  }

  function vaultBase() {
    var base = root.vaultPathResolved;
    if (!base) {
      base = root.effectiveVaultPath();
    }
    if (!base || base.charAt(0) !== "/")
      return "";
    return base.replace(/\/$/, "");
  }

  function absPathFor(rel) {
    if (!root.isSafeRel(rel))
      return "";
    var base = root.vaultBase();
    if (!base)
      return "";
    return base + "/" + String(rel);
  }

  function launchArgvFor(mode, row) {
    if (mode === "obsidian")
      return ["obsidian", row.action];
    var kind = row.kind || "Note";
    var forcedObsidian = kind === "Canvas" || kind === "Base" || kind === "Daily Note" || kind === "Daily Pin" || kind === "Template";
    var opener = mode === "omawrite" ? "omawrite" : mode === "neovim" ? "nvim" : mode === "hype" ? "hype" : root.cfg("opener", "") || "obsidian";
    var lowered = String(opener).toLowerCase();
    if (!forcedObsidian) {
      var abs = root.absPathFor(row.rel);
      if (!abs)
        return [];
      if (lowered === "omawrite")
        return ["omawrite", abs];
      if (lowered === "hype")
        return ["hype", "open", abs];
      if (lowered === "neovim" || lowered === "nvim" || lowered === "vim")
        return ["omarchy", "launch", "tui", "--app-id=nvim-obsidian", "nvim", abs];
      if (lowered !== "obsidian")
        return [String(opener), abs];
    }
    return ["obsidian", row.action];
  }

  function activateIndex(index, mode) {
    if (index < 0 || index >= displayModel.count)
      return;
    var row = displayModel.get(index);
    var kind = row.kind || "Note";
    var argv = root.launchArgvFor(mode || "", row);
    if (!argv || argv.length === 0)
      return;
    var needsFile = kind === "New Note" && argv[0] !== "obsidian";
    root.opened = false;
    if (needsFile) {
      var base = root.vaultBase();
      var rel = String(row.rel || "");
      if (!base || !root.isSafeRel(rel))
        return;
      if (ensureProc.running)
        return;
      root.pendingLaunch = argv;
      root.hasPendingLaunch = true;
      ensureProc.collected = "";
      ensureProc.command = [root.ensureScript, base, rel];
      ensureProc.running = true;
      return;
    }
    Util.execArgv(argv);
  }

  ListModel {
    id: displayModel
  }

  function killProc(proc) {
    try {
      proc.signal(9);
    } catch (e) {}
    proc.running = false;
  }

  Timer {
    id: searchWatchdog
    interval: root.searchTimeoutMs
    repeat: false
    onTriggered: {
      if (searchProc.running) {
        searchProc.timedOut = true;
        searchProc.collected = "";
        searchProc.collectedBytes = 0;
        root.killProc(searchProc);
      }
    }
  }

  Process {
    id: searchProc
    property string collected: ""
    property int collectedBytes: 0
    property bool overflowed: false
    property bool timedOut: false
    property int serial: 0
    stdout: SplitParser {
      onRead: function (data) {
        if (searchProc.overflowed || searchProc.timedOut)
          return;
        var chunk = String(data + "\n");
        if (searchProc.collectedBytes + chunk.length > root.maxSearchBytes) {
          searchProc.overflowed = true;
          searchProc.collected = "";
          searchProc.collectedBytes = 0;
          root.killProc(searchProc);
          return;
        }
        searchProc.collected += chunk;
        searchProc.collectedBytes += chunk.length;
      }
    }
    stderr: SplitParser {
      onRead: function (data) {
        if (searchProc.overflowed || searchProc.timedOut)
          return;
        searchProc.collectedBytes += String(data + "\n").length;
        if (searchProc.collectedBytes > root.maxSearchBytes) {
          searchProc.overflowed = true;
          searchProc.collected = "";
          searchProc.collectedBytes = 0;
          root.killProc(searchProc);
        }
      }
    }
    onExited: {
      searchWatchdog.stop();
      if (searchProc.serial !== root.searchSerial)
        return;
      var failed = searchProc.overflowed || searchProc.timedOut;
      var output = String(searchProc.collected);
      searchProc.collected = "";
      searchProc.collectedBytes = 0;
      searchProc.overflowed = false;
      searchProc.timedOut = false;
      if (failed) {
        root.searchPending = false;
        return;
      }
      root.allItems = root.parseResults(output);
      root.filter();
      if (root.searchPending) {
        root.searchPending = false;
        root.runSearch();
      }
    }
  }

  // ensure-note.sh proves the canonical destination stays beneath the
  // canonical vault root before mkdir/touch. Launch only on its success.
  Process {
    id: ensureProc
    property string collected: ""
    stdout: SplitParser {
      onRead: function (data) {
        ensureProc.collected += data + "\n";
      }
    }
    onExited: function (exitCode) {
      var output = String(ensureProc.collected || "").trim();
      ensureProc.collected = "";
      if (!root.hasPendingLaunch)
        return;
      root.hasPendingLaunch = false;
      if (exitCode !== 0 || !output)
        return;
      launchProc.command = root.pendingLaunch;
      launchProc.running = true;
    }
  }

  Process {
    id: launchProc
  }

  Timer {
    id: pasteWatchdog
    interval: root.pasteTimeoutMs
    repeat: false
    onTriggered: {
      if (pasteProc.running) {
        pasteProc.timedOut = true;
        pasteProc.collected = "";
        pasteProc.collectedBytes = 0;
        pasteProc.stderrBytes = 0;
        root.killProc(pasteProc);
      }
    }
  }

  Process {
    id: pasteProc
    property string collected: ""
    property int collectedBytes: 0
    property int stderrBytes: 0
    property bool overflowed: false
    property bool timedOut: false
    property int serial: 0
    stdout: SplitParser {
      onRead: function (data) {
        if (pasteProc.overflowed || pasteProc.timedOut)
          return;
        var chunk = String(data + "\n");
        if (pasteProc.collectedBytes + chunk.length > root.maxPasteBytes) {
          pasteProc.overflowed = true;
          pasteProc.collected = "";
          pasteProc.collectedBytes = 0;
          root.killProc(pasteProc);
          return;
        }
        pasteProc.collected += chunk;
        pasteProc.collectedBytes += chunk.length;
      }
    }
    stderr: SplitParser {
      onRead: function (data) {
        if (pasteProc.overflowed || pasteProc.timedOut)
          return;
        var chunk = String(data + "\n");
        if (pasteProc.stderrBytes + chunk.length > root.maxPasteBytes) {
          pasteProc.overflowed = true;
          pasteProc.collected = "";
          pasteProc.collectedBytes = 0;
          root.killProc(pasteProc);
          return;
        }
        pasteProc.stderrBytes += chunk.length;
      }
    }
    onExited: function (exitCode) {
      pasteWatchdog.stop();
      var text = pasteProc.collected;
      var failed = pasteProc.overflowed || pasteProc.timedOut;
      var stale = pasteProc.serial !== root.pasteSerial;
      pasteProc.collected = "";
      pasteProc.collectedBytes = 0;
      pasteProc.stderrBytes = 0;
      pasteProc.overflowed = false;
      pasteProc.timedOut = false;
      if (stale || failed || exitCode !== 0)
        return;
      root.applyPaste(text);
    }
  }

  PointerMoveGate {
    id: pointerGate
    referenceItem: card
  }

  PanelWindow {
    id: panel
    visible: root.opened
    anchors {
      top: true
      bottom: true
      left: true
      right: true
    }
    color: "transparent"
    WlrLayershell.namespace: "obsidian-search"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.close()
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: Math.min(root.cardHeight, panel.height - Style.gapsOut * 2)
      radius: root.cornerRadius
      anchors.centerIn: parent
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea {
        anchors.fill: parent
        onClicked: {}
      }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function (event) {
          if (event.key === Qt.Key_Escape) {
            if (root.filterText)
              root.setFilter("");
            else
              root.close();
            event.accepted = true;
          } else if (event.matches(StandardKey.Paste)) {
            root.pasteClipboard();
            event.accepted = true;
          } else if (Util.editsFilter(event, root.filterText)) {
            root.setFilter(Util.editedFilter(event, root.filterText));
            event.accepted = true;
          } else if (event.key === Qt.Key_Up) {
            root.select(-1);
            event.accepted = true;
          } else if (event.key === Qt.Key_Down) {
            root.select(1);
            event.accepted = true;
          } else if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_K || event.key === Qt.Key_P)) {
            root.select(-1);
            event.accepted = true;
          } else if ((event.modifiers & Qt.ControlModifier) && (event.key === Qt.Key_J || event.key === Qt.Key_N)) {
            root.select(1);
            event.accepted = true;
          } else if (event.key === Qt.Key_PageUp) {
            root.select(-6);
            event.accepted = true;
          } else if (event.key === Qt.Key_PageDown) {
            root.select(6);
            event.accepted = true;
          } else if ((event.modifiers & Qt.AltModifier) && event.key === Qt.Key_O) {
            if (root.cursorActive)
              root.activateIndex(root.selectedIndex, "obsidian");
            else if (displayModel.count > 0)
              root.cursorActive = true;
            event.accepted = true;
          } else if ((event.modifiers & Qt.AltModifier) && event.key === Qt.Key_W) {
            if (root.cursorActive)
              root.activateIndex(root.selectedIndex, "omawrite");
            else if (displayModel.count > 0)
              root.cursorActive = true;
            event.accepted = true;
          } else if ((event.modifiers & Qt.AltModifier) && event.key === Qt.Key_N) {
            if (root.cursorActive)
              root.activateIndex(root.selectedIndex, "neovim");
            else if (displayModel.count > 0)
              root.cursorActive = true;
            event.accepted = true;
          } else if ((event.modifiers & Qt.AltModifier) && event.key === Qt.Key_H) {
            if (root.cursorActive)
              root.activateIndex(root.selectedIndex, "hype");
            else if (displayModel.count > 0)
              root.cursorActive = true;
            event.accepted = true;
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter || event.key === Qt.Key_Right) {
            if (root.cursorActive)
              root.activateIndex(root.selectedIndex);
            else if (displayModel.count > 0)
              root.cursorActive = true;
            event.accepted = true;
          } else if (event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127 && (event.modifiers === Qt.NoModifier || event.modifiers === Qt.ShiftModifier)) {
            root.setFilter(root.filterText + event.text);
            event.accepted = true;
          }
        }

        Column {
          anchors.fill: parent
          anchors.topMargin: card.contentTopInset
          anchors.rightMargin: card.contentRightInset
          anchors.bottomMargin: card.contentBottomInset
          anchors.leftMargin: card.contentLeftInset
          spacing: root.contentSpacing

          Rectangle {
            width: parent.width
            height: root.headerHeight
            radius: root.cornerRadius
            color: "transparent"

            Text {
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: root.filterText || "Search notes…"
              textFormat: Text.PlainText
              color: root.foreground
              opacity: root.filterText ? 1 : 0.58
              font.family: root.fontFamily
              font.pixelSize: Style.font.heading
              elide: Text.ElideRight
            }
          }

          Item {
            width: parent.width
            height: root.cardHeight - root.contentMargin * 2 - root.headerHeight - root.contentSpacing

            ListView {
              id: resultList
              anchors.fill: parent
              model: displayModel
              clip: true
              spacing: Style.space(4)
              boundsBehavior: Flickable.StopAtBounds

              delegate: BorderSurface {
                id: row
                required property int index
                required property string icon
                required property string label
                required property string detail

                readonly property bool hasCursor: root.cursorActive && index === root.selectedIndex

                width: ListView.view.width
                height: root.rowHeight
                radius: root.cornerRadius
                color: hasCursor ? root.selectedBackground : "transparent"
                borderSpec: hasCursor ? Border.surfaceSpec("menu", "selected-border", root.selectedText, 0) : Border.none()

                Text {
                  text: row.icon
                  color: row.hasCursor ? root.selectedText : root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.title
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(14)
                  anchors.verticalCenter: parent.verticalCenter
                }

                Column {
                  anchors.left: parent.left
                  anchors.leftMargin: Style.space(46)
                  anchors.right: parent.right
                  anchors.rightMargin: Style.space(12)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  Text {
                    width: parent.width
                    text: row.label
                    textFormat: Text.PlainText
                    color: row.hasCursor ? root.selectedText : root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.heading
                    elide: Text.ElideRight
                  }

                  Text {
                    width: parent.width
                    text: row.detail
                    textFormat: Text.PlainText
                    visible: row.detail.length > 0
                    color: row.hasCursor ? root.selectedText : root.foreground
                    opacity: 0.5
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    elide: Text.ElideRight
                  }
                }

                MouseArea {
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onPositionChanged: function (mouse) {
                    root.selectFromPointer(row.index, row, mouse);
                  }
                  onClicked: {
                    root.cursorActive = true;
                    root.selectedIndex = row.index;
                    root.activateIndex(row.index);
                  }
                }
              }
            }

            Column {
              anchors.centerIn: parent
              spacing: Style.space(8)
              visible: displayModel.count === 0 && !searchProc.running

              Text {
                text: "󰠮"
                color: root.selectedText
                opacity: 0.8
                font.family: root.fontFamily
                font.pixelSize: Style.font.displayLarge
                horizontalAlignment: Text.AlignHCenter
                width: parent.width
              }

              Text {
                text: root.filterText ? "No matches for “" + root.filterText + "”" : "No notes found"
                textFormat: Text.PlainText
                color: root.foreground
                opacity: 0.7
                font.family: root.fontFamily
                font.pixelSize: Style.font.title
                horizontalAlignment: Text.AlignHCenter
                width: parent.width
              }
            }
          }
        }
      }
    }
  }
}
