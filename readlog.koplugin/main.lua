--[[
Read log: tracks start/finish dates and rereads for each book.

Data lives in <koreader>/settings/readlog.lua, keyed by the book's content
digest (falls back to file path), so it survives renaming/moving files.
]]

local ConfirmBox = require("ui/widget/confirmbox")
local DataStorage = require("datastorage")
local LuaSettings = require("luasettings")
local Menu = require("ui/widget/menu")
local MultiInputDialog = require("ui/widget/multiinputdialog")
local Notification = require("ui/widget/notification")
local Screen = require("device").screen
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local T = require("ffi/util").template
local _ = require("gettext")

local DATE_FMT = "%Y-%m-%d"

local function today()
    return os.date(DATE_FMT)
end

-- Returns a timestamp (noon of that day) for a valid YYYY-MM-DD string, else nil.
local function toTime(s)
    if type(s) ~= "string" then return nil end
    local y, m, d = s:match("^(%d%d%d%d)-(%d%d)-(%d%d)$")
    if not y then return nil end
    local t = os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }
    if not t or os.date(DATE_FMT, t) ~= s then return nil end
    return t
end

local function daysBetween(a, b)
    local ta, tb = toTime(a), toTime(b)
    if not ta or not tb then return nil end
    return math.floor((tb - ta) / 86400 + 0.5)
end

local function formatRead(i, r)
    local text = T(_("#%1  %2 – %3"), i, r.started or "?", r.finished or _("in progress"))
    local d = daysBetween(r.started, r.finished or today())
    if d then
        text = text .. T(_("  (%1 d)"), d)
    end
    return text
end

local function finishedCount(entry)
    local n = 0
    for _i, r in ipairs(entry.reads) do
        if r.finished then n = n + 1 end
    end
    return n
end

local function lastDate(entry)
    local last = entry.reads[#entry.reads]
    return last and (last.finished or last.started) or ""
end

local ReadLog = WidgetContainer:extend{
    name = "readlog",
    is_doc_only = false,
}

---------------------------------------------------------------------------
-- Setup & storage
---------------------------------------------------------------------------

function ReadLog:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/readlog.lua")
    self.books = self.settings:readSetting("books") or {}
    self.ui.menu:registerToMainMenu(self)
end

function ReadLog:save()
    self.settings:saveSetting("books", self.books)
    self.settings:flush()
end

function ReadLog:opt(name)
    local v = self.settings:readSetting(name)
    if v == nil then return true end -- all options default to on
    return v
end

function ReadLog:toggleOpt(name)
    self.settings:saveSetting(name, not self:opt(name))
    self.settings:flush()
end

function ReadLog:getBookKey()
    local doc = self.ui.document
    if not doc then return nil end
    -- ReaderUI stores the partial md5 in the sidecar before ReaderReady fires.
    -- It's the same value the Statistics plugin uses as book.md5.
    local md5 = self.ui.doc_settings and self.ui.doc_settings:readSetting("partial_md5_checksum")
    if md5 and md5 ~= "" then return md5 end
    return doc.file
end

function ReadLog:ensureEntry()
    local doc = self.ui.document
    local entry = self.books[self.cur_key]
    if not entry then
        entry = { reads = {} }
        self.books[self.cur_key] = entry
    end
    local ok, props = pcall(function() return doc:getProps() end)
    props = ok and props or {}
    local filename = (doc.file:match("([^/]+)$") or doc.file):gsub("%.[^.]+$", "")
    entry.title = (props.title and props.title ~= "") and props.title or filename
    entry.authors = props.authors
    entry.path = doc.file
    return entry
end

---------------------------------------------------------------------------
-- Events
---------------------------------------------------------------------------

function ReadLog:onReaderReady()
    self.cur_key = self:getBookKey()
    if not self.cur_key then return end
    local entry = self:ensureEntry()
    local last = entry.reads[#entry.reads]

    if not last then
        if self:opt("auto_start") then
            table.insert(entry.reads, { started = today() })
        end
    elseif last.finished and self:opt("ask_reread") then
        -- Book was finished before but is now sitting near the beginning: likely a reread.
        local pct = self.ui.doc_settings and self.ui.doc_settings:readSetting("percent_finished") or 1
        if pct < 0.05 then
            UIManager:scheduleIn(1, function()
                UIManager:show(ConfirmBox:new{
                    text = _("This book is marked as finished, but you're back at the start. Log a reread?"),
                    ok_text = _("Log reread"),
                    cancel_text = _("No"),
                    ok_callback = function()
                        table.insert(entry.reads, { started = today() })
                        self:save()
                        Notification:notify(_("Reread started"))
                    end,
                })
            end)
        end
    end
    self:save()
end

function ReadLog:onEndOfBook()
    if not self.cur_key or not self:opt("auto_finish") then return end
    local entry = self.books[self.cur_key]
    if not entry then return end
    local last = entry.reads[#entry.reads]
    if last and not last.finished then
        last.finished = today()
    elseif not last then
        table.insert(entry.reads, { finished = today() })
    else
        return -- already logged as finished; don't double count
    end
    self:save()
    Notification:notify(_("Logged as finished"))
end

---------------------------------------------------------------------------
-- Editing
---------------------------------------------------------------------------

function ReadLog:editRead(key, idx, on_done)
    local entry = self.books[key]
    local r = idx and entry.reads[idx] or {}
    local dlg
    dlg = MultiInputDialog:new{
        title = idx and T(_("Edit read #%1"), idx) or _("Add a read"),
        fields = {
            { text = r.started or "", hint = "YYYY-MM-DD", description = _("Started") },
            { text = r.finished or "", hint = "YYYY-MM-DD", description = _("Finished (empty = in progress)") },
        },
        buttons = {
            {
                {
                    text = _("Cancel"),
                    id = "close",
                    callback = function() UIManager:close(dlg) end,
                },
                {
                    text = _("Save"),
                    is_enter_default = true,
                    callback = function()
                        local f = dlg:getFields()
                        local s, e = f[1] or "", f[2] or ""
                        s, e = s:match("^%s*(.-)%s*$"), e:match("^%s*(.-)%s*$")
                        if s == "" and e == "" then
                            Notification:notify(_("Enter at least one date"))
                            return
                        end
                        if (s ~= "" and not toTime(s)) or (e ~= "" and not toTime(e)) then
                            Notification:notify(_("Use the format YYYY-MM-DD"))
                            return
                        end
                        if s ~= "" and e ~= "" and e < s then
                            Notification:notify(_("Finish date is before start date"))
                            return
                        end
                        r.started = s ~= "" and s or nil
                        r.finished = e ~= "" and e or nil
                        if not idx then table.insert(entry.reads, r) end
                        table.sort(entry.reads, function(a, b)
                            return (a.started or a.finished or "") < (b.started or b.finished or "")
                        end)
                        self:save()
                        UIManager:close(dlg)
                        if on_done then on_done() end
                    end,
                },
            },
        },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function ReadLog:deleteRead(key, idx, on_done)
    local entry = self.books[key]
    UIManager:show(ConfirmBox:new{
        text = T(_("Delete read #%1?"), idx),
        ok_text = _("Delete"),
        ok_callback = function()
            table.remove(entry.reads, idx)
            self:save()
            if on_done then on_done() end
        end,
    })
end

---------------------------------------------------------------------------
-- Lists
---------------------------------------------------------------------------

function ReadLog:showHistory(key, existing_menu)
    local entry = self.books[key]
    if not entry then return end
    local menu = existing_menu

    local function refresh() self:showHistory(key, menu) end

    local items = {
        {
            text = _("+ Add a read…"),
            callback = function() self:editRead(key, nil, refresh) end,
        },
    }
    for i, r in ipairs(entry.reads) do
        table.insert(items, {
            text = formatRead(i, r),
            callback = function() self:editRead(key, i, refresh) end,
            hold_callback = function() self:deleteRead(key, i, refresh) end,
        })
    end
    local n = finishedCount(entry)
    local title = T(_("%1 (finished %2×)"), entry.title or "?", n)

    if menu then
        menu:switchItemTable(title, items)
    else
        menu = Menu:new{
            title = title,
            item_table = items,
            is_borderless = true,
            is_popout = false,
            title_bar_fm_style = true,
            covers_fullscreen = true,
            width = Screen:getWidth(),
            height = Screen:getHeight(),
        }
        UIManager:show(menu)
    end
end

function ReadLog:showLibrary()
    local keys = {}
    for k in pairs(self.books) do table.insert(keys, k) end
    table.sort(keys, function(a, b) return lastDate(self.books[a]) > lastDate(self.books[b]) end)

    local items = {}
    for _i, k in ipairs(keys) do
        local entry = self.books[k]
        local last = entry.reads[#entry.reads]
        local mandatory = finishedCount(entry) .. "×"
        if last and not last.finished then mandatory = "▶ " .. mandatory end
        table.insert(items, {
            text = entry.title or "?",
            mandatory = mandatory,
            callback = function() self:showHistory(k) end,
        })
    end
    if #items == 0 then
        Notification:notify(_("No books logged yet"))
        return
    end
    UIManager:show(Menu:new{
        title = _("Read log – all books"),
        item_table = items,
        is_borderless = true,
        is_popout = false,
        title_bar_fm_style = true,
        covers_fullscreen = true,
        width = Screen:getWidth(),
        height = Screen:getHeight(),
    })
end

---------------------------------------------------------------------------
-- Menu
---------------------------------------------------------------------------

function ReadLog:currentEntry()
    return self.cur_key and self.books[self.cur_key] or nil
end

function ReadLog:statusText()
    local entry = self:currentEntry()
    if not entry or #entry.reads == 0 then return _("Not logged yet") end
    local n = #entry.reads
    local last = entry.reads[n]
    if not last.finished then
        local d = daysBetween(last.started, today())
        return T(_("Read #%1 in progress since %2%3"), n, last.started or "?",
            d and T(_(" (%1 d)"), d) or "")
    end
    return T(_("Last finished %1 · %2 read(s) total"), last.finished, finishedCount(entry))
end

function ReadLog:primaryActionText()
    local entry = self:currentEntry()
    local last = entry and entry.reads[#entry.reads]
    if last and not last.finished then return _("Mark as finished today") end
    if last then return _("Start a reread today") end
    return _("Mark as started today")
end

function ReadLog:primaryAction()
    local entry = self:currentEntry()
    if not entry then return end
    local last = entry.reads[#entry.reads]
    if last and not last.finished then
        last.finished = today()
    else
        table.insert(entry.reads, { started = today() })
    end
    self:save()
end

function ReadLog:getSubMenu()
    local items = {}
    if self:currentEntry() then
        table.insert(items, {
            text_func = function() return self:statusText() end,
            enabled_func = function() return false end,
        })
        table.insert(items, {
            text_func = function() return self:primaryActionText() end,
            keep_menu_open = true,
            callback = function(tm)
                self:primaryAction()
                if tm then tm:updateItems() end
            end,
        })
        table.insert(items, {
            text = _("History of this book"),
            callback = function() self:showHistory(self.cur_key) end,
            separator = true,
        })
    end
    table.insert(items, {
        text = _("All books"),
        callback = function() self:showLibrary() end,
    })
    table.insert(items, {
        text = _("Settings"),
        sub_item_table = {
            {
                text = _("Start log when a book is first opened"),
                checked_func = function() return self:opt("auto_start") end,
                keep_menu_open = true,
                callback = function() self:toggleOpt("auto_start") end,
            },
            {
                text = _("Log finish when reaching the end"),
                checked_func = function() return self:opt("auto_finish") end,
                keep_menu_open = true,
                callback = function() self:toggleOpt("auto_finish") end,
            },
            {
                text = _("Offer to log a reread when restarting a finished book"),
                checked_func = function() return self:opt("ask_reread") end,
                keep_menu_open = true,
                callback = function() self:toggleOpt("ask_reread") end,
            },
        },
    })
    return items
end

function ReadLog:addToMainMenu(menu_items)
    menu_items.readlog = {
        text = _("Read log"),
        sorting_hint = "more_tools",
        sub_item_table_func = function() return self:getSubMenu() end,
    }
end

return ReadLog
