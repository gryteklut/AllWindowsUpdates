#!/usr/bin/env node
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const wxsPath = join(root, "app/src-tauri/wix/main.wxs");
const xml = readFileSync(wxsPath, "utf8");

const required = [
  'Id="APPENGINE"',
  'Value="Auto"',
  'Id="CHECKFREQUENCY"',
  'Value="Daily"',
  'Id="QUIETHOURS"',
  'Value="08:00-18:00"',
  'Id="RESTARTMODE"',
  'Value="Tonight"',
  'Id="AUTOSTART"',
  'Value="1"',
  'Id="UPDATESTORE"',
  'Id="UPDATEOFFICE"',
  'Id="UPDATEDRIVERS"',
  'Session.Property("UPDATESTORE")',
  'Session.Property("UPDATEOFFICE")',
  'Session.Property("UPDATEDRIVERS")',
  'Script="vbscript"',
  "Initialize-UpdateDock.ps1",
  'Id="WindowsFolder"',
  'Id="System64Folder"',
  'File worker\\Initialize-UpdateDock.ps1',
  'Execute="deferred"',
  'Impersonate="no"',
  'After="InstallFiles"',
  'Before="RemoveFiles"',
  'Id="WriteInstallProps"',
  'REMOVE="ALL" AND NOT UPGRADINGPRODUCTCODE',
  "{{product_name}}",
  "{{resources}}",
  'Id="LaunchApplication" Impersonate="yes"',
];

let failed = false;
for (const token of required) {
  if (!xml.includes(token)) {
    console.error("FAIL: missing", token);
    failed = true;
  } else {
    console.log("OK:", token);
  }
}

const opens = (xml.match(/<Wix[\s>]/g) || []).length;
const closes = (xml.match(/<\/Wix>/g) || []).length;
if (opens !== 1 || closes !== 1) {
  console.error("FAIL: expected a single Wix root");
  failed = true;
} else {
  console.log("OK: Wix root");
}

if (!xml.includes('Id="InitializeUpdateDock"') || !xml.includes('Id="CleanupUpdateDock"')) {
  console.error("FAIL: missing install custom actions");
  failed = true;
}

const tauriConf = readFileSync(join(root, "app/src-tauri/tauri.conf.json"), "utf8");
if (/"trayIcon"\s*:/.test(tauriConf)) {
  console.error("FAIL: tauri.conf.json must not define trayIcon when Rust builds the tray");
  failed = true;
} else {
  console.log("OK: no duplicate trayIcon in tauri.conf.json");
}

if (failed) process.exit(1);
console.log("WiX template looks complete.");
