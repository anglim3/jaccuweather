const test = require('node:test');
const assert = require('assert/strict');
const { execFileSync } = require('child_process');
const fs = require('fs');
const path = require('path');

const root = path.resolve(__dirname, '..');
const read = (p) => fs.readFileSync(path.join(root, p), 'utf8');

const currentView = read('ios/Jaccuweather/Views/CurrentConditionsView.swift');
const appSwift = read('ios/Jaccuweather/JaccuweatherApp.swift');
const viewModel = read('ios/Jaccuweather/ViewModels/WeatherViewModel.swift');
const theme = read('ios/Jaccuweather/Theme.swift');
const sheets = read('ios/Jaccuweather/Views/MethodologySheets.swift');
const forecastView = read('ios/Jaccuweather/Views/ForecastView.swift');

test('Weekly Snow Totals card renders a Swift Charts bar chart and gates -demoSnow to DEBUG', () => {
  assert.match(currentView, /^import Charts/m);
  const snowSection = currentView.slice(
    currentView.indexOf('private func snowCard'),
    currentView.indexOf('private func snowPeriod')
  );
  assert.match(snowSection, /snow\.periods\.flatMap\(\\\.days\)/);
  assert.match(snowSection, /Chart \{/);
  assert.match(snowSection, /BarMark\(/);
  assert.match(snowSection, /\.foregroundStyle\(theme\.accent\)/);
  assert.match(snowSection, /UnevenRoundedRectangle\(topLeadingRadius:\s*6,\s*bottomLeadingRadius:\s*0,\s*bottomTrailingRadius:\s*0,\s*topTrailingRadius:\s*6\)/);
  assert.match(snowSection, /String\(format:\s*"%\.1f\\""/);
  assert.match(snowSection, /accessibilityIdentifier\("weekly-snow-chart"\)/);

  const debugBlock = appSwift.slice(appSwift.indexOf('#if DEBUG'), appSwift.indexOf('#else'));
  const releaseBlock = appSwift.slice(appSwift.indexOf('#else'), appSwift.indexOf('#endif'));
  assert.match(debugBlock, /static var demoSnow:\s*Bool/);
  assert.match(debugBlock, /-demoSnow/);
  assert.match(releaseBlock, /static var demoSnow:\s*Bool \{ false \}/);

  const publishSnow = viewModel.slice(
    viewModel.indexOf('private func publishSnow('),
    viewModel.indexOf('private func apply(')
  );
  assert.match(publishSnow, /#if DEBUG[\s\S]*LaunchArgs\.demoSnow[\s\S]*demoSnowSummary\(\)/);
});

test('Now footer omits OpenMeteoCreditLine and keeps ensemble-unavailable-note', () => {
  assert.equal(theme.includes('struct OpenMeteoCreditLine'), false);
  const scroll = theme.slice(
    theme.indexOf('struct TabScreenScroll'),
    theme.indexOf('private struct PullRefreshInstaller')
  );
  assert.equal(scroll.includes('Ensemble values are averaged for display.'), false);
  assert.equal(scroll.includes('Weather data by Open-Meteo.com'), false);
  assert.match(scroll, /ensemble-unavailable-note/);

  const moonSheet = sheets.slice(sheets.indexOf('struct MoonSheet'));
  assert.equal(moonSheet.includes('utc_offset_seconds'), false);
  assert.equal(moonSheet.includes('SunCalc + formatInstantInLocation'), false);
  for (const label of ['Moonrise', 'Moonset', 'Illumination', 'Next full', 'Next new']) {
    assert.ok(moonSheet.includes(`"${label}"`), `MoonSheet keeps ${label}`);
  }
});

test('HourlyStrip starts flush left without half-viewport sideInset and keeps center scroll', () => {
  const hourlyStrip = forecastView.slice(
    forecastView.indexOf('private struct HourlyStrip'),
    forecastView.indexOf('// MARK: - Lazy 14-Day List')
  );
  assert.equal(hourlyStrip.includes('ForecastStripSync.sideInset'), false);
  assert.match(hourlyStrip, /\.padding\(\.horizontal,\s*ForecastLayout\.spacingXS\)/);
  assert.match(hourlyStrip, /proxy\.scrollTo\(id,\s*anchor:\s*\.center\)/);
});

test('Forecast and Snow chart Y-axis unit and values share the same trailing vertical', () => {
  assert.match(theme, /static let yAxisValueWidth:\s*CGFloat\s*=\s*28/);
  assert.match(theme, /func jwChartYAxisUnit\(/);
  assert.match(theme, /chartYAxisLabel\(position:\s*\.topLeading,\s*alignment:\s*\.trailing,\s*spacing:\s*6\)/);
  assert.match(theme, /\.frame\(width:\s*ForecastLayout\.yAxisValueWidth,\s*alignment:\s*\.trailing\)/);

  const snowSection = currentView.slice(
    currentView.indexOf('private func snowChart'),
    currentView.indexOf('private func snowDayLabel')
  );
  assert.match(snowSection, /\.jwChartYAxisUnit\("in",\s*color:\s*theme\.muted\)/);
  assert.match(snowSection, /AxisValueLabel\(horizontalSpacing:\s*0\)/);
  assert.match(snowSection, /\.frame\(width:\s*ForecastLayout\.yAxisValueWidth,\s*alignment:\s*\.trailing\)/);

  const axisStyle = forecastView.slice(
    forecastView.indexOf('private struct ForecastAxisStyle'),
    forecastView.indexOf('private struct ChartScrubSurface')
  );
  assert.equal(axisStyle.includes('centered: true'), false);
  assert.match(axisStyle, /\.jwChartYAxisUnit\(unit,\s*color:\s*theme\.text\.opacity\(0\.82\)\)/);
  assert.match(axisStyle, /AxisValueLabel\(centered:\s*false,\s*anchor:\s*\.top,\s*collisionResolution:\s*\.disabled,\s*offsetsMarks:\s*false,\s*horizontalSpacing:\s*0\)/);
  assert.match(axisStyle, /\.overlay\(alignment:\s*\.top\)/);
  assert.match(axisStyle, /\.chartXScale\(range:\s*\.plotDimension\(startPadding:\s*16,\s*endPadding:\s*16\)\)/);
  assert.match(axisStyle, /AxisValueLabel\(horizontalSpacing:\s*0\)/);
  assert.match(axisStyle, /\.padding\(\.trailing,\s*ForecastLayout\.yAxisTrailingPadding\)/);
});

test('Now and Forecast polish guardrails: zero new SF Symbols, zero card gradients, untouched pbxproj', () => {
  assert.equal((currentView.match(/Image\(systemName:/g) || []).length, 4);
  assert.doesNotMatch(currentView, /LinearGradient|RadialGradient|AngularGradient/);
  const moonSheet = sheets.slice(sheets.indexOf('struct MoonSheet'));
  assert.equal((moonSheet.match(/Image\(systemName:/g) || []).length, 0);
  const diff = execFileSync(
    'git',
    ['diff', 'origin/ios/main', '--', 'ios/Jaccuweather.xcodeproj/project.pbxproj'],
    { cwd: root, encoding: 'utf8' }
  );
  assert.equal(diff.trim(), '', 'project.pbxproj must remain untouched');
});
