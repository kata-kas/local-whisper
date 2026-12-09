-- local_whisper.notepad — meeting notepad window (live transcript + notes)
-- Part of local-whisper; loaded by ~/.hammerspoon/init.lua.

local M = {}

local meetingNotepad = nil

-- Notepad HTML
local function meetingNotepadHTML(meetingTitle)
    return [[<!DOCTYPE html>
<html>
<head>
<meta charset="utf-8">
<style>
    * { margin: 0; padding: 0; box-sizing: border-box; }
    body {
        font-family: -apple-system, BlinkMacSystemFont, sans-serif;
        background: #1a1a2e;
        color: #e0e0e0;
        display: flex;
        flex-direction: column;
        height: 100vh;
        overflow: hidden;
    }
    .header {
        padding: 10px 14px;
        background: #16213e;
        border-bottom: 1px solid #0f3460;
        display: flex;
        justify-content: space-between;
        align-items: center;
        flex-shrink: 0;
    }
    .header h2 {
        font-size: 13px;
        color: #e94560;
        font-weight: 600;
    }
    .header-right {
        display: flex;
        align-items: center;
        gap: 10px;
    }
    .timer {
        font-size: 12px;
        color: #888;
        font-family: monospace;
    }
    .stop-btn {
        border: none;
        border-radius: 6px;
        background: #e94560;
        color: #fff;
        font-size: 11px;
        font-weight: 600;
        padding: 6px 10px;
        cursor: pointer;
    }
    .stop-btn:hover { background: #f15c74; }
    .stop-btn:disabled {
        background: #5b2a34;
        color: #c9a7af;
        cursor: default;
    }
    .tabs {
        display: flex;
        background: #16213e;
        border-bottom: 1px solid #0f3460;
        flex-shrink: 0;
    }
    .tab {
        padding: 6px 14px;
        font-size: 12px;
        cursor: pointer;
        color: #888;
        border-bottom: 2px solid transparent;
    }
    .tab.active {
        color: #e94560;
        border-bottom-color: #e94560;
    }
    .tab:hover { color: #ccc; }
    .panel {
        flex: 1;
        display: none;
        overflow: hidden;
    }
    .panel.active { display: flex; flex-direction: column; }
    .notes-hint {
        padding: 10px 14px 0 14px;
        font-size: 11px;
        line-height: 1.4;
        color: #7f8aa3;
    }
    #notes {
        flex: 1;
        background: #1a1a2e;
        color: #e0e0e0;
        border: none;
        padding: 12px 14px;
        font-size: 13px;
        line-height: 1.5;
        resize: none;
        outline: none;
        font-family: -apple-system, BlinkMacSystemFont, sans-serif;
    }
    #notes::placeholder { color: #555; }
    #panel-transcript { overflow-y: auto; }
    #transcript {
        padding: 12px 14px 0 14px;
        font-size: 12px;
        line-height: 1.6;
        color: #bbb;
        white-space: pre-wrap;
    }
    .transcript-empty {
        padding: 12px 14px;
        color: #6e7890;
        font-size: 12px;
    }
    .line { margin-bottom: 10px; }
    .line-head { font-size: 10px; margin-bottom: 2px; }
    .who { font-weight: 700; margin-right: 6px; }
    .who-me { color: #4fd1c5; }
    .who-them { color: #f6ad55; }
    .when { color: #6e7890; }
    .line-text { color: #d6d6d6; }
    .line.live .line-text { color: #8b93a7; font-style: italic; }
    #live { padding: 0 14px 10px 14px; font-size: 12px; line-height: 1.6; white-space: pre-wrap; flex-shrink: 0; }
    .status {
        padding: 4px 14px;
        font-size: 11px;
        color: #555;
        background: #16213e;
        border-top: 1px solid #0f3460;
        flex-shrink: 0;
    }
</style>
</head>
<body>
    <div class="header">
        <h2>]] .. meetingTitle .. [[</h2>
        <div class="header-right">
            <span class="timer" id="timer">0:00</span>
            <button class="stop-btn" id="stop-btn" onclick="requestStop()">Stop &amp; Save</button>
        </div>
    </div>
    <div class="tabs">
        <div class="tab active" onclick="switchTab('transcript')">Live Transcript</div>
        <div class="tab" onclick="switchTab('notes')">My Notes</div>
    </div>
    <div class="panel" id="panel-notes">
        <div class="notes-hint">Use this pane for your own notes. They are saved with the transcript.</div>
        <textarea id="notes" placeholder="Type your meeting notes here...&#10;&#10;Tips:&#10;- Key decisions&#10;- Action items&#10;- Questions to follow up"></textarea>
    </div>
    <div class="panel active" id="panel-transcript">
        <div class="transcript-empty" id="transcript-empty">Listening... text appears as people speak. Your mic is <b>Me</b>, call audio is <b>Them</b>.</div>
        <div id="transcript"></div>
        <div id="live"></div>
    </div>
    <div class="status" id="status">Loading transcription model...</div>
<script>
    window.stopRequested = false;

    function switchTab(name) {
        document.querySelectorAll('.tab').forEach(t => t.classList.remove('active'));
        document.querySelectorAll('.panel').forEach(p => p.classList.remove('active'));
        document.querySelector('.tab[onclick*="' + name + '"]').classList.add('active');
        document.getElementById('panel-' + name).classList.add('active');
    }

    // Timer
    let startTime = Date.now();
    let timerInterval = setInterval(() => {
        let elapsed = Math.floor((Date.now() - startTime) / 1000);
        let min = Math.floor(elapsed / 60);
        let sec = elapsed % 60;
        document.getElementById('timer').textContent = min + ':' + (sec < 10 ? '0' : '') + sec;
    }, 1000);

    function stopTimer() {
        if (timerInterval) { clearInterval(timerInterval); timerInterval = null; }
    }

    // Transcript rendering (called from Lua with JSON-encoded objects).
    // All text goes through textContent, never innerHTML.
    function buildLine(o, live) {
        let div = document.createElement('div');
        div.className = 'line' + (live ? ' live' : '');
        let head = document.createElement('div');
        head.className = 'line-head';
        let who = document.createElement('span');
        who.className = 'who ' + (o.speaker === 'Me' ? 'who-me' : 'who-them');
        who.textContent = o.speaker;
        head.appendChild(who);
        if (o.time) {
            let when = document.createElement('span');
            when.className = 'when';
            when.textContent = o.time;
            head.appendChild(when);
        }
        let text = document.createElement('div');
        text.className = 'line-text';
        text.textContent = o.text;
        div.appendChild(head);
        div.appendChild(text);
        return div;
    }
    function nearBottom(el) { return el.scrollHeight - el.scrollTop - el.clientHeight < 60; }
    function hideEmpty() {
        let empty = document.getElementById('transcript-empty');
        if (empty) empty.remove();
    }
    // Insert a final line, keeping lines ordered by start time
    function commitLine(o) {
        hideEmpty();
        let panel = document.getElementById('panel-transcript');
        let stick = nearBottom(panel);
        let container = document.getElementById('transcript');
        let div = buildLine(o, false);
        div.id = 'line-' + o.id;
        div.dataset.start = o.start;
        let before = null;
        for (const el of container.children) {
            if (parseFloat(el.dataset.start) > o.start) { before = el; break; }
        }
        container.insertBefore(div, before);
        if (stick) panel.scrollTop = panel.scrollHeight;
    }
    function removeLine(id) {
        let el = document.getElementById('line-' + id);
        if (el) el.remove();
    }
    // Show/replace (or clear, with empty text) the in-progress line for a speaker
    function setLive(o) {
        let panel = document.getElementById('panel-transcript');
        let stick = nearBottom(panel);
        let liveBox = document.getElementById('live');
        let existing = document.getElementById('live-' + o.speaker);
        if (!o.text) { if (existing) existing.remove(); return; }
        hideEmpty();
        let div = buildLine(o, true);
        div.id = 'live-' + o.speaker;
        if (existing) liveBox.replaceChild(div, existing); else liveBox.appendChild(div);
        if (stick) panel.scrollTop = panel.scrollHeight;
    }

    function setStatus(msg) {
        document.getElementById('status').textContent = msg;
    }

    function requestStop() {
        window.stopRequested = true;
        let button = document.getElementById('stop-btn');
        button.disabled = true;
        button.textContent = 'Stopping...';
        setStatus('Stopping meeting and saving notes...');
        stopTimer();
    }

    function setStoppingState() {
        let button = document.getElementById('stop-btn');
        button.disabled = true;
        button.textContent = 'Stopping...';
        stopTimer();
    }

    function setSavedState() {
        let button = document.getElementById('stop-btn');
        button.disabled = true;
        button.textContent = 'Saved';
        stopTimer();
    }

    function getNotes() {
        return document.getElementById('notes').value;
    }
</script>
</body>
</html>]]
end

-- Create and show the notepad window
local function showMeetingNotepad()
    if meetingNotepad then meetingNotepad:delete(); meetingNotepad = nil end

    local screen = hs.screen.mainScreen():frame()
    local w, h = 380, 500
    local x = screen.x + screen.w - w - 20
    local y = screen.y + 60

    local title = os.date("Meeting — %H:%M")

    meetingNotepad = hs.webview.new({ x = x, y = y, w = w, h = h })
    meetingNotepad:windowStyle({ "titled", "closable", "resizable", "miniaturizable" })
    meetingNotepad:level(hs.canvas.windowLevels.floating)
    meetingNotepad:allowTextEntry(true)
    meetingNotepad:windowTitle("Meeting Notes")
    meetingNotepad:html(meetingNotepadHTML(title))
    meetingNotepad:show()
    meetingNotepad:bringToFront()
end

-- Get user notes from the notepad
local function getMeetingNotes(callback)
    if not meetingNotepad then callback(""); return end
    meetingNotepad:evaluateJavaScript("getNotes()", function(result, err)
        callback(result or "")
    end)
end

-- Call a notepad JS function with one JSON-encoded object argument.
-- JSON is a valid JS literal, so transcript text can't break out of it.
local function notepadCall(fn, obj)
    if not meetingNotepad then return end
    local ok, json = pcall(hs.json.encode, obj)
    if not ok or not json then return end
    meetingNotepad:evaluateJavaScript(fn .. "(" .. json .. ")")
end

local function notepadCommitLine(line)
    notepadCall("commitLine", { id = line.id, speaker = line.speaker, time = line.time,
        start = line.startSec, text = line.text })
end

local function notepadRemoveLine(id)
    if not meetingNotepad then return end
    meetingNotepad:evaluateJavaScript("removeLine(" .. math.floor(id) .. ")")
end

local function notepadSetLive(speaker, text)
    notepadCall("setLive", { speaker = speaker, text = text or "" })
end

local function setNotepadStatus(msg)
    if not meetingNotepad then return end
    local escaped = msg:gsub("\\", "\\\\"):gsub("'", "\\'")
    meetingNotepad:evaluateJavaScript("setStatus('" .. escaped .. "')")
end

local function setNotepadStoppingState()
    if not meetingNotepad then return end
    meetingNotepad:evaluateJavaScript("setStoppingState()")
end

local function setNotepadSavedState()
    if not meetingNotepad then return end
    meetingNotepad:evaluateJavaScript("setSavedState()")
end

-- Calls cb() if the user pressed Stop in the notepad
function M.checkStopRequested(cb)
    if not meetingNotepad then return end
    meetingNotepad:evaluateJavaScript("window.stopRequested === true", function(result)
        if result == true or result == "true" or result == 1 then cb() end
    end)
end

M.show = showMeetingNotepad
M.getNotes = getMeetingNotes
M.commitLine = notepadCommitLine
M.removeLine = notepadRemoveLine
M.setLive = notepadSetLive
M.setStatus = setNotepadStatus
M.setStopping = setNotepadStoppingState
M.setSaved = setNotepadSavedState

return M
