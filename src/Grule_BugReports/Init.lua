-- Part of Grule. The game names a saved file after the addon folder that declares it, so this
-- folder exists only to give problem reports a file of their own with a name that says what it is:
--   WTF/Account/<account>/SavedVariables/Grule_BugReports.lua
-- Grule (Report.lua) fills the table. If a saved file exists the game replaces this empty
-- table with it before either addon's ADDON_LOADED, so the table existing is how Grule knows
-- this folder is installed and enabled.
Grule_BugReports = Grule_BugReports or {}
