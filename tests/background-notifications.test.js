const test = require("node:test");
const assert = require("assert/strict");
const { execFileSync } = require("child_process");
const fs = require("fs");
const path = require("path");

const root = path.resolve(__dirname, "..");
const read = (rel) => fs.readFileSync(path.join(root, rel), "utf8");

test("Info.plist declares fetch background mode and refresh task identifier", () => {
  const plist = read("ios/Jaccuweather/Info.plist");
  assert.match(plist, /<key>UIBackgroundModes<\/key>\s*<array>[\s\S]*?<string>fetch<\/string>/);
  assert.match(
    plist,
    /<key>BGTaskSchedulerPermittedIdentifiers<\/key>\s*<array>[\s\S]*?<string>cloud\.janglim\.jaccuweather\.refresh<\/string>/
  );
});

test("JaccuweatherApp registers background app refresh and schedules on background", () => {
  const app = read("ios/Jaccuweather/JaccuweatherApp.swift");
  assert.match(app, /\.backgroundTask\(\.appRefresh\(BackgroundNotificationRefresh\.taskIdentifier\)\)/);
  assert.match(app, /await BackgroundNotificationRefresh\.runBackgroundRefresh\(\)/);
  assert.match(app, /phase == \.background[\s\S]*?BackgroundNotificationRefresh\.syncSchedule\(\)/);
});

test("coordinators never prompt in background, sync delivered keys, and cancel pending requests when off", () => {
  const alerts = read("ios/Jaccuweather/Services/AlertNotificationCoordinator.swift");
  assert.match(alerts, /static let taskIdentifier = "cloud\.janglim\.jaccuweather\.refresh"/);
  assert.match(alerts, /static let alertRefreshInterval: TimeInterval = 30 \* 60/);
  assert.match(alerts, /static let forecastOnlyRefreshInterval: TimeInterval = 3 \* 60 \* 60/);
  assert.match(alerts, /anyNotificationEnabled/);
  assert.match(alerts, /allowPermissionPrompt: false/);
  assert.match(alerts, /syncDeliveredPrecipKeys/);
  assert.match(alerts, /cancelPendingScheduledPrecip/);
  assert.match(alerts, /UNTimeIntervalNotificationTrigger/);

  const freeze = read("ios/Jaccuweather/Services/FreezeNotificationCoordinator.swift");
  assert.match(freeze, /syncDeliveredKeys/);
  assert.match(freeze, /cancelPendingScheduled/);
  assert.match(freeze, /UNTimeIntervalNotificationTrigger/);

  const wind = read("ios/Jaccuweather/Services/WindGustNotificationCoordinator.swift");
  assert.match(wind, /syncDeliveredKeys/);
  assert.match(wind, /cancelPendingScheduled/);
  assert.match(wind, /UNTimeIntervalNotificationTrigger/);
});

test("WeatherViewModel schedules background refresh and passes 48 hours to precip coordinator", () => {
  const vm = read("ios/Jaccuweather/ViewModels/WeatherViewModel.swift");
  assert.ok((vm.match(/BackgroundNotificationRefresh\.syncSchedule\(\)/g) || []).length >= 5);
  assert.match(vm, /hourlyRows\.prefix\(48\)/);
  assert.match(vm, /PrecipNotificationCopy\.scheduledNotices\(/);
});

test("scheduled precip, freeze, and wind notification helpers pass Swift checks", () => {
  const sdk = execFileSync("xcrun", ["--sdk", "macosx", "--show-sdk-path"], { encoding: "utf8" }).trim();
  const binary = path.join("/tmp", "background-notifications-check");
  execFileSync("xcrun", [
    "swiftc",
    "-sdk", sdk,
    "-o", binary,
    path.join(root, "ios/Jaccuweather/Services/PrecipNotificationCopy.swift"),
    path.join(root, "ios/Jaccuweather/Services/FreezeWarningCopy.swift"),
    path.join(root, "ios/Jaccuweather/Services/WindGustNotificationCopy.swift"),
    path.join(root, "tests/background-notifications-check.swift")
  ], { cwd: root, stdio: "pipe" });
  const output = execFileSync(binary, { encoding: "utf8" });
  assert.match(output, /ok/);
});
