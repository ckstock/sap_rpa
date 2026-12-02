const assert = require("assert");
const fs = require("fs");
const path = require("path");
const vm = require("vm");

const repoRoot = path.resolve(__dirname, "..");
const scripts = [
  "assets/js/portal-state.js",
  "assets/js/portal-utils.js",
  "assets/js/portal-api.js",
  "assets/js/portal-render.js",
  "assets/js/portal-actions.js"
];

const context = {
  console,
  URL,
  URLSearchParams,
  TextDecoder,
  Uint8Array,
  atob: value => Buffer.from(value, "base64").toString("binary"),
  setTimeout: () => 0,
  clearTimeout: () => {},
  Blob: function Blob() {},
  location: { href: "http://localhost/rpa/" },
  localStorage: {
    data: new Map(),
    getItem(key) { return this.data.has(key) ? this.data.get(key) : null; },
    setItem(key, value) { this.data.set(key, String(value)); },
    removeItem(key) { this.data.delete(key); }
  },
  __inputs: Object.create(null),
  document: {
    title: "SAP RPA",
    getElementById(id) {
      return context.__inputs[id] || null;
    },
    querySelectorAll() {
      return [];
    },
    createElement() {
      return { click() {}, style: {}, setAttribute() {} };
    },
    body: { appendChild() {}, removeChild() {} }
  },
  window: {
    self: null,
    top: null,
    history: { replaceState() {} },
    location: { href: "http://localhost/rpa/" }
  },
  navigator: {},
  lucide: { createIcons() {} }
};
context.window.self = context.window;
context.window.top = context.window;
context.globalThis = context;

vm.createContext(context);
for (const script of scripts) {
  vm.runInContext(fs.readFileSync(path.join(repoRoot, script), "utf8"), context, { filename: script });
}

async function runInPortal(code) {
  return vm.runInContext(`(async () => { ${code} })()`, context);
}

async function captureRunParams(setup) {
  return runInPortal(`
    ${setup}
    let captured = null;
    bridgeFetch = async (path, options = {}) => {
      captured = JSON.parse(options.body);
      return { runId: "RUN-FRONTEND-TEST" };
    };
    await createBridgeRun(buildRunPayload());
    return captured.params;
  `);
}

(async () => {
  const zfi057InitialMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.bridge.defaultExecutionDateRange = { period: "2026.07.27", weekEnd: "2026.08.02", year: 2026, week: 31 };
    state.form.tCode = "ZFI057";
    state.form.useTestDateOverride = true;
    return {
      kind: state.form.testDateKind,
      markup: renderTestDateOverrideControl({ tcode: "ZFI057" })
    };
  `);
  assert.equal(zfi057InitialMarkup.kind, "range");
  assert.doesNotMatch(zfi057InitialMarkup.markup, /id="testDateKind"/);
  assert.match(zfi057InitialMarkup.markup, /id="testIsoWeek"/);
  assert.match(zfi057InitialMarkup.markup, /id="testDateStart"/);
  assert.match(zfi057InitialMarkup.markup, /id="testDateEnd"/);

  const test888Payload = await captureRunParams(`
    state.bridge.allowTestDateOverride = true;
    state.bridge.defaultExecutionDateRange = { period: "2026.07.27", weekEnd: "2026.08.02", year: 2026, week: 31 };
    state.form.tCode = "ZFI057";
    state.form.plants = ["2800"];
    state.form.factoryGroup = "PINGHU_ALL";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "week";
    state.form.testIsoWeek = "2026-W18";
    state.form.notify = true;
    state.form.useDefaultNotifyUser = true;
  `);
  assert.equal(test888Payload.dateMode, "testOverride");
  assert.equal(test888Payload.testDateMode, "testOverride");
  assert.equal(test888Payload.testDateKind, "week");
  assert.equal(test888Payload.testIsoWeek, "2026-W18");
  assert.equal(test888Payload.period, "2026.04.27");
  assert.equal(test888Payload.weekEnd, "2026.05.03");
  assert.equal(test888Payload.year, "2026");
  assert.equal(test888Payload.week, "18");
  assert.equal(test888Payload.runStrategy, "auto3step");

  const zfi057RangePayload = await captureRunParams(`
    state.bridge.allowTestDateOverride = true;
    state.form.tCode = "ZFI057";
    state.form.plants = ["2800"];
    state.form.factoryGroup = "PINGHU_ALL";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "range";
    state.form.testIsoWeek = "2026-W18";
    state.form.testDateStart = "2026-04-29";
    state.form.testDateEnd = "2026-05-03";
    state.form.notify = true;
    state.form.useDefaultNotifyUser = true;
  `);
  assert.equal(zfi057RangePayload.testDateKind, "range");
  assert.equal(Object.prototype.hasOwnProperty.call(zfi057RangePayload, "testIsoWeek"), false);
  assert.equal(zfi057RangePayload.period, "2026.04.29");
  assert.equal(zfi057RangePayload.weekEnd, "2026.05.03");
  assert.equal(zfi057RangePayload.year, "2026");
  assert.equal(zfi057RangePayload.week, "18");

  const zfi072aPayload = await captureRunParams(`
    state.bridge.allowTestDateOverride = true;
    state.form.tCode = "ZFI072A";
    state.form.plants = ["5021"];
    state.form.factoryGroup = "PINGHU_ALL";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "range";
    state.form.testIsoWeek = "2026-W18";
    state.form.testDateStart = "2026-01-01";
    state.form.testDateEnd = "2026-01-02";
    state.form.notify = true;
    state.form.useDefaultNotifyUser = true;
  `);
  assert.equal(zfi072aPayload.testDateKind, "week");
  assert.equal(zfi072aPayload.testIsoWeek, "2026-W18");
  assert.equal(zfi072aPayload.period, "2026.04.27");
  assert.equal(zfi072aPayload.weekEnd, "2026.05.03");
  assert.equal(Object.prototype.hasOwnProperty.call(zfi072aPayload, "testDateStart"), false);
  assert.equal(Object.prototype.hasOwnProperty.call(zfi072aPayload, "testDateEnd"), false);

  const normalizedWeekFormats = await runInPortal(`
    return ["2026W18", "2026-18", "2026 18", "2026年18周"].map(normalizeIsoWeekText);
  `);
  assert.deepEqual([...normalizedWeekFormats], ["2026-W18", "2026-W18", "2026-W18", "2026-W18"]);

  const rangePreviewMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.form.tCode = "ZFI057";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "range";
    state.form.testDateStart = "2026-04-27";
    state.form.testDateEnd = "2026-05-03";
    return renderTestDateOverrideControl({ tcode: "ZFI057" });
  `);
  assert.doesNotMatch(rangePreviewMarkup, /id="testDateKind"/);
  assert.match(rangePreviewMarkup, /id="testIsoWeek"/);
  assert.match(rangePreviewMarkup, /id="testDateStart"[^>]*value="2026-04-27"(?![^>]*readonly)/);
  assert.match(rangePreviewMarkup, /id="testDateEnd"[^>]*value="2026-05-03"(?![^>]*readonly)/);

  const weekPreviewMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.form.tCode = "ZFI057";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "week";
    state.form.testIsoWeek = "2026-W18";
    return renderTestDateOverrideControl({ tcode: "ZFI057" });
  `);
  assert.match(weekPreviewMarkup, /id="testIsoWeek"[^>]*value="2026-W18"(?![^>]*readonly)/);
  assert.match(weekPreviewMarkup, /id="testDateStart"/);
  assert.match(weekPreviewMarkup, /id="testDateEnd"/);

  const scheduleRangePreviewMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.scheduleForm.tCode = "ZFI057";
    state.scheduleForm.useTestDateOverride = true;
    state.scheduleForm.testDateKind = "range";
    state.scheduleForm.testDateStart = "2026-04-27";
    state.scheduleForm.testDateEnd = "2026-05-03";
    return renderScheduleTestDateOverrideControl("ZFI057");
  `);
  assert.doesNotMatch(scheduleRangePreviewMarkup, /id="scheduleTestDateKind"/);
  assert.match(scheduleRangePreviewMarkup, /id="scheduleTestIsoWeek"/);
  assert.match(scheduleRangePreviewMarkup, /id="scheduleTestDateStart"[^>]*value="2026-04-27"(?![^>]*readonly)/);
  assert.match(scheduleRangePreviewMarkup, /id="scheduleTestDateEnd"[^>]*value="2026-05-03"(?![^>]*readonly)/);

  const scheduleDateOnlyMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.scheduleForm.tCode = "ZFI072N";
    state.scheduleForm.useTestDateOverride = true;
    state.scheduleForm.testDateKind = "week";
    state.scheduleForm.testDateStart = "2026-04-27";
    state.scheduleForm.testDateEnd = "2026-05-03";
    return renderScheduleTestDateOverrideControl("ZFI072N");
  `);
  assert.doesNotMatch(scheduleDateOnlyMarkup, /id="scheduleTestDateKind"/);
  assert.doesNotMatch(scheduleDateOnlyMarkup, /id="scheduleTestIsoWeek"/);
  assert.match(scheduleDateOnlyMarkup, /id="scheduleTestDateStart"[^>]*value="2026-04-27"(?![^>]*readonly)/);
  assert.match(scheduleDateOnlyMarkup, /id="scheduleTestDateEnd"[^>]*value="2026-05-03"(?![^>]*readonly)/);

  const weekOnlyCodes = ["ZFI072A"];
  const weekAndRangeCodes = ["ZFI057"];
  const dateOnlyCodes = [
    "ZCO019", "ZCO020", "ZFI019NA", "ZFI019NL", "ZFI072N", "ZFI080", "ZFI080B", "ZFI148", "ZFIR034"
  ];
  const noExternalDateParamCodes = [];
  const dateControlCodes = [...weekOnlyCodes, ...weekAndRangeCodes, ...dateOnlyCodes];
  const dateControlMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "week";
    return ${JSON.stringify(dateControlCodes)}.map(code => [code, renderTestDateOverrideControl({ tcode: code })]);
  `);
  dateControlMarkup.forEach(([code, markup]) => {
    assert.match(markup, /id="useTestDateOverride"/, `${code} must show the test-date control`);
  });

  const dateInputMarkup = await runInPortal(`
    return {
      weekOnly: ${JSON.stringify(weekOnlyCodes)}.map(code => [code, renderTestDateOverrideControl({ tcode: code })]),
      weekAndRange: ${JSON.stringify(weekAndRangeCodes)}.map(code => [code, renderTestDateOverrideControl({ tcode: code })]),
      dateOnly: ${JSON.stringify(dateOnlyCodes)}.map(code => [code, renderTestDateOverrideControl({ tcode: code })]),
      none: ${JSON.stringify(noExternalDateParamCodes)}.map(code => [code, renderTestDateOverrideControl({ tcode: code })])
    };
  `);
  dateInputMarkup.weekOnly.forEach(([code, markup]) => {
    assert.doesNotMatch(markup, /id="testDateKind"/, `${code} must not show a source selector`);
    assert.match(markup, /id="testIsoWeek"/, `${code} must show the ISO week input`);
    assert.doesNotMatch(markup, /id="testDateStart"/, `${code} must not show a start-date input`);
    assert.doesNotMatch(markup, /id="testDateEnd"/, `${code} must not show an end-date input`);
  });
  dateInputMarkup.weekAndRange.forEach(([code, markup]) => {
    assert.doesNotMatch(markup, /id="testDateKind"/, `${code} must not hide either input behind a selector`);
    assert.match(markup, /id="testIsoWeek"/, `${code} must show the ISO week input`);
    assert.match(markup, /id="testDateStart"/, `${code} must show a start-date input`);
    assert.match(markup, /id="testDateEnd"/, `${code} must show an end-date input`);
  });
  dateInputMarkup.dateOnly.forEach(([code, markup]) => {
    assert.doesNotMatch(markup, /id="testDateKind"/, `${code} must not show the source selector`);
    assert.doesNotMatch(markup, /id="testIsoWeek"/, `${code} must not show an ISO week input`);
    assert.match(markup, /id="testDateStart"/, `${code} must show a start-date input`);
    assert.match(markup, /id="testDateEnd"/, `${code} must show an end-date input`);
  });
  dateInputMarkup.none.forEach(([code, markup]) => {
    assert.equal(markup, "", `${code} must not show a test-date control`);
  });

  const scheduleInputMarkup = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.scheduleForm.useTestDateOverride = true;
    state.scheduleForm.testDateKind = "week";
    return {
      weekOnly: ${JSON.stringify(weekOnlyCodes)}.map(code => [code, renderScheduleTestDateOverrideControl(code)]),
      weekAndRange: ${JSON.stringify(weekAndRangeCodes)}.map(code => [code, renderScheduleTestDateOverrideControl(code)]),
      dateOnly: ${JSON.stringify(dateOnlyCodes)}.map(code => [code, renderScheduleTestDateOverrideControl(code)]),
      none: ${JSON.stringify(noExternalDateParamCodes)}.map(code => [code, renderScheduleTestDateOverrideControl(code)])
    };
  `);
  scheduleInputMarkup.weekOnly.forEach(([code, markup]) => {
    assert.match(markup, /id="scheduleTestIsoWeek"/, `${code} schedule must show the ISO week input`);
    assert.doesNotMatch(markup, /id="scheduleTestDateStart"/, `${code} schedule must not show a start-date input`);
  });
  scheduleInputMarkup.weekAndRange.forEach(([code, markup]) => {
    assert.doesNotMatch(markup, /id="scheduleTestDateKind"/, `${code} schedule must not hide either input behind a selector`);
    assert.match(markup, /id="scheduleTestIsoWeek"/, `${code} schedule must show the ISO week input`);
    assert.match(markup, /id="scheduleTestDateStart"/, `${code} schedule must show a start-date input`);
    assert.match(markup, /id="scheduleTestDateEnd"/, `${code} schedule must show an end-date input`);
  });
  scheduleInputMarkup.dateOnly.forEach(([code, markup]) => {
    assert.doesNotMatch(markup, /id="scheduleTestDateKind"/, `${code} schedule must not show a source selector`);
    assert.doesNotMatch(markup, /id="scheduleTestIsoWeek"/, `${code} schedule must not show an ISO week input`);
    assert.match(markup, /id="scheduleTestDateStart"/, `${code} schedule must show a start-date input`);
    assert.match(markup, /id="scheduleTestDateEnd"/, `${code} schedule must show an end-date input`);
  });
  scheduleInputMarkup.none.forEach(([code, markup]) => {
    assert.equal(markup, "", `${code} schedule must not show a test-date control`);
  });

  const saveCardMarkup = await runInPortal(`
    return ${JSON.stringify(["ZFI072A", "ZFI072N", "ZFI080", "ZFI080B", "ZCO019", "ZFI019NA", "ZFI019NL"])}
      .map(code => [code, renderTestDateOverrideControl({ tcode: code })]);
  `);
  saveCardMarkup.forEach(([code, markup]) => {
    assert.match(markup, /id="useTestDateOverride"/, `${code} save card must show the test-date control`);
  });
  const zfi072aSaveMarkup = saveCardMarkup.find(([code]) => code === "ZFI072A")[1];
  assert.match(zfi072aSaveMarkup, /id="testIsoWeek"/);
  assert.doesNotMatch(zfi072aSaveMarkup, /id="testDateStart"/);
  ["ZFI072N", "ZFI080", "ZFI080B", "ZCO019", "ZFI019NA", "ZFI019NL"].forEach(code => {
    const markup = saveCardMarkup.find(([itemCode]) => itemCode === code)[1];
    assert.doesNotMatch(markup, /id="testIsoWeek"/, `${code} save card must not show ISO week input`);
    assert.match(markup, /id="testDateStart"/, `${code} save card must show a start-date input`);
    assert.match(markup, /id="testDateEnd"/, `${code} save card must show an end-date input`);
  });

  const dateOnlyPayload = await captureRunParams(`
    state.bridge.allowTestDateOverride = true;
    state.form.tCode = "ZFI072N";
    state.form.plants = ["2800"];
    state.form.factoryGroup = "PINGHU_ALL";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "week";
    state.form.testIsoWeek = "2026-W18";
    state.form.testDateStart = "2026-04-27";
    state.form.testDateEnd = "2026-05-03";
    state.form.notify = true;
    state.form.useDefaultNotifyUser = true;
  `);
  assert.equal(dateOnlyPayload.testDateKind, "range");
  assert.equal(Object.prototype.hasOwnProperty.call(dateOnlyPayload, "testIsoWeek"), false);
  assert.equal(dateOnlyPayload.period, "2026.04.27");
  assert.equal(dateOnlyPayload.weekEnd, "2026.05.03");
  assert.equal(dateOnlyPayload.year, "2026");
  assert.equal(dateOnlyPayload.week, "18");

  const prodPayload = await captureRunParams(`
    state.bridge.allowTestDateOverride = false;
    state.form.tCode = "ZFI057";
    state.form.plants = ["2800"];
    state.form.factoryGroup = "PINGHU_ALL";
    state.form.useTestDateOverride = true;
    state.form.testDateKind = "week";
    state.form.testIsoWeek = "2026-W18";
    state.form.notify = true;
    state.form.useDefaultNotifyUser = true;
  `);
  assert.equal(prodPayload.runStrategy, "auto3step");
  ["dateMode", "testDateMode", "testDateKind", "testIsoWeek", "period", "weekEnd", "year", "week"].forEach(key => {
    assert.equal(Object.prototype.hasOwnProperty.call(prodPayload, key), false, `prod payload must not include ${key}`);
  });

  const protocol = await runInPortal(`
    state.bridge.allowTestDateOverride = false;
    state.form.tCode = "ZFI057";
    state.form.plants = ["2800"];
    state.form.factoryGroup = "PINGHU_ALL";
    state.form.useTestDateOverride = true;
    state.form.testIsoWeek = "2026-W18";
    return buildProtocolUrl("RUN-PROTOCOL-TEST");
  `);
  assert.equal(protocol.includes("dateMode=testOverride"), false);
  assert.equal(protocol.includes("period=2026.04.27"), false);
  assert.equal(protocol.includes("weekEnd=2026.05.03"), false);
  assert.equal(protocol.includes("runStrategy=auto3step"), true);

  const schedulePayload = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.bridge.defaultExecutionDateRange = { period: "2026.07.27", weekEnd: "2026.08.02", year: 2026, week: 31 };
    state.scheduleForm = {
      id: "SCH-FRONTEND-TEST",
      tCode: "ZFI057",
      factoryGroup: "PINGHU_ALL",
      plants: ["2800"],
      weekday: "thursday",
      useTestDateOverride: true,
      testDateKind: "range",
      testDateStart: "2026-04-27",
      testDateEnd: "2026-05-03",
      notifyStart: false,
      notifySuccess: false,
      notifyFail: false,
      enabled: true
    };
    __inputs = {
      scheduleTCode: { value: "ZFI057" },
      scheduleFactoryGroup: { value: "PINGHU_ALL" },
      schedulePlants: { value: "2800" },
      scheduleFrequency: { value: "weekly" },
      scheduleWeekday: { value: "thursday" },
      scheduleEnabled: { checked: true },
      scheduleTime: { value: "08:00" },
      scheduleName: { value: "SCH-FRONTEND-TEST" },
      scheduleUseTestDateOverride: { checked: true },
      scheduleTestDateKind: { value: "range" },
      scheduleTestDateStart: { value: "2026-04-27" },
      scheduleTestDateEnd: { value: "2026-05-03" },
      scheduleNotifyStart: { checked: false },
      scheduleNotifySuccess: { checked: false },
      scheduleNotifyFail: { checked: false }
    };
    return buildScheduleConfigPayload();
  `);
  assert.equal(schedulePayload.params.dateMode, "testOverride");
  assert.equal(schedulePayload.params.testDateMode, "testOverride");
  assert.equal(schedulePayload.params.testDateKind, "range");
  assert.equal(schedulePayload.params.period, "2026.04.27");
  assert.equal(schedulePayload.params.weekEnd, "2026.05.03");
  assert.equal(schedulePayload.params.year, "2026");
  assert.equal(schedulePayload.params.week, "18");
  assert.equal(schedulePayload.weekday, "thursday");
  assert.equal(schedulePayload.frequencyText, "每周四");
  assert.equal(schedulePayload.params.scheduleWeekMode, "previous");
  assert.equal(Object.prototype.hasOwnProperty.call(schedulePayload.params, "weekday"), false);

  const newSchedulePayload = await runInPortal(`
    state.bridge.allowTestDateOverride = false;
    state.scheduleForm = {
      id: "",
      tCode: "ZFI148",
      factoryGroup: "PINGHU_ALL",
      plants: ["1022", "1024"],
      weekday: "tuesday",
      notifyStart: false,
      notifySuccess: false,
      notifyFail: false,
      enabled: true
    };
    __inputs = {
      scheduleTCode: { value: "ZFI148" },
      scheduleFactoryGroup: { value: "PINGHU_ALL" },
      schedulePlants: { value: "1022,1024" },
      scheduleFrequency: { value: "weekly" },
      scheduleWeekMode: { value: "current" },
      scheduleWeekday: { value: "tuesday" },
      scheduleEnabled: { checked: true },
      scheduleTime: { value: "20:00" },
      scheduleName: { value: "ZFI148 - 推送大数据平台" },
      scheduleUseTestDateOverride: { checked: false },
      scheduleNotifyStart: { checked: false },
      scheduleNotifySuccess: { checked: false },
      scheduleNotifyFail: { checked: false }
    };
    return buildScheduleConfigPayload();
  `);
  assert.equal(newSchedulePayload.id, "", "new schedule payload must let the API allocate a non-colliding id");
  assert.equal(newSchedulePayload.params.scheduleWeekMode, "current");
  assert.equal(Object.prototype.hasOwnProperty.call(newSchedulePayload.params, "period"), false,
    "current-week dates must be resolved at trigger time");

  const scheduleRanges = await runInPortal(`
    state.bridge.defaultExecutionDateRange = { period: "2025.12.22", weekEnd: "2025.12.28" };
    return {
      previous: getScheduledWeekDateRange("previous"),
      current: getScheduledWeekDateRange("current"),
      legacy: getScheduledWeekDateRange(),
      preview: getScheduleScopeChips({ tCode: "ZFIR034", params: { scheduleWeekMode: "current" } }),
      stored: getScheduleScopeChips({ tCode: "ZFIR034", params: { period: "2026.03.02", weekEnd: "2026.03.08" } })
    };
  `);
  assert.equal(scheduleRanges.previous.period, "2025.12.22");
  assert.equal(scheduleRanges.legacy.weekEnd, "2025.12.28");
  assert.equal(scheduleRanges.current.period, "2025.12.29");
  assert.equal(scheduleRanges.current.weekEnd, "2026.01.04");
  assert.match(scheduleRanges.preview, /2025\.12\.29/);
  assert.match(scheduleRanges.preview, /2026\.01\.04/);
  assert.match(scheduleRanges.stored, /2026\.03\.02/);
  assert.match(scheduleRanges.stored, /2026\.03\.08/);

  const editedScheduleModes = await runInPortal(`
    state.bridge.allowTestDateOverride = false;
    const oldTask = normalizeScheduleTaskFromApi({
      id: "SCH-OLD", tcode: "ZFI148", factoryGroup: "PINGHU_ALL", plants: ["1022"],
      paramsJson: '{"plants":"1022"}'
    });
    const currentTask = normalizeScheduleTaskFromApi({
      id: "SCH-CURRENT", tcode: "ZFI148", factoryGroup: "PINGHU_ALL", plants: ["1022"],
      paramsJson: '{"plants":"1022","scheduleWeekMode":"current"}'
    });
    scheduleTasks = [oldTask, currentTask];
    openScheduleModal("SCH-OLD");
    const oldMode = state.scheduleForm.scheduleWeekMode;
    openScheduleModal("SCH-CURRENT");
    return { oldMode, currentMode: state.scheduleForm.scheduleWeekMode };
  `);
  assert.equal(editedScheduleModes.oldMode, "previous");
  assert.equal(editedScheduleModes.currentMode, "current");

  const saveNewScheduleCall = await runInPortal(`
    let calls = [];
    bridgeFetch = async (path, options = {}) => {
      calls.push({ path, method: options.method || "GET", body: options.body ? JSON.parse(options.body) : null });
      return { ok: true, id: "SCH-012", schedule: { ...(options.body ? JSON.parse(options.body) : {}), id: "SCH-012", tcode: "ZFI148" } };
    };
    const saved = await saveScheduleTask({
      id: "",
      name: "ZFI148 - 推送大数据平台",
      tCode: "ZFI148",
      transactionCode: "ZFI148",
      factoryGroup: "PINGHU_ALL",
      plants: ["1022"],
      time: "20:00",
      execTime: "20:00",
      frequency: "weekly",
      weekday: "tuesday",
      params: { plants: "1022", factoryGroup: "PINGHU_ALL" },
      enabled: true
    });
    return { calls, saved };
  `);
  assert.equal(saveNewScheduleCall.calls.length, 1);
  assert.equal(saveNewScheduleCall.calls[0].path, "/api/schedules");
  assert.equal(saveNewScheduleCall.calls[0].method, "POST");
  assert.equal(Object.prototype.hasOwnProperty.call(saveNewScheduleCall.calls[0].body, "id"), false);
  assert.equal(saveNewScheduleCall.saved.id, "SCH-012");

  const saveExistingScheduleCall = await runInPortal(`
    let calls = [];
    bridgeFetch = async (path, options = {}) => {
      if (path === "/api/config") throw new Error("schedule save must not use full config overwrite");
      calls.push({ path, method: options.method || "GET", body: options.body ? JSON.parse(options.body) : null });
      return { ok: true, id: "SCH-009", schedule: { ...(options.body ? JSON.parse(options.body) : {}), id: "SCH-009", tcode: "ZCO019", params: { runStrategy: "summary" } } };
    };
    const saved = await saveScheduleTask({
      id: "SCH-009",
      name: "ZCO019 - 标准材料成本（汇总保存）",
      tCode: "ZCO019",
      transactionCode: "ZCO019",
      factoryGroup: "PINGHU_ALL",
      plants: ["1022"],
      time: "20:00",
      execTime: "20:00",
      frequency: "weekly",
      weekday: "monday",
      params: { plants: "1022", factoryGroup: "PINGHU_ALL", runStrategy: "summary" },
      enabled: true
    });
    return { calls, saved };
  `);
  assert.equal(saveExistingScheduleCall.calls.length, 1);
  assert.equal(saveExistingScheduleCall.calls[0].path, "/api/schedules/SCH-009");
  assert.equal(saveExistingScheduleCall.calls[0].method, "PUT");
  assert.equal(saveExistingScheduleCall.calls[0].body.id, "SCH-009");
  assert.equal(saveExistingScheduleCall.saved.id, "SCH-009");
  assert.equal(saveExistingScheduleCall.saved.params.runStrategy, "summary");

  const scheduleWeekPayload = await runInPortal(`
    state.bridge.allowTestDateOverride = true;
    state.scheduleForm = {
      id: "SCH-FRONTEND-WEEK",
      tCode: "ZFI057",
      factoryGroup: "PINGHU_ALL",
      plants: ["2800"],
      useTestDateOverride: true,
      testDateKind: "week",
      testIsoWeek: "2026-W18",
      testDateStart: "2026-04-27",
      testDateEnd: "2026-05-03",
      notifyStart: false,
      notifySuccess: false,
      notifyFail: false,
      enabled: true
    };
    __inputs = {
      scheduleTCode: { value: "ZFI057" },
      scheduleFactoryGroup: { value: "PINGHU_ALL" },
      schedulePlants: { value: "2800" },
      scheduleFrequency: { value: "weekly" },
      scheduleEnabled: { checked: true },
      scheduleTime: { value: "08:00" },
      scheduleName: { value: "SCH-FRONTEND-WEEK" },
      scheduleUseTestDateOverride: { checked: true },
      scheduleTestIsoWeek: { value: "2026-W18" },
      scheduleTestDateStart: { value: "2026-04-27" },
      scheduleTestDateEnd: { value: "2026-05-03" },
      scheduleNotifyStart: { checked: false },
      scheduleNotifySuccess: { checked: false },
      scheduleNotifyFail: { checked: false }
    };
    return buildScheduleConfigPayload();
  `);
  assert.equal(scheduleWeekPayload.params.testDateKind, "week");
  assert.equal(scheduleWeekPayload.params.testIsoWeek, "2026-W18");
  assert.equal(scheduleWeekPayload.params.period, "2026.04.27");
  assert.equal(scheduleWeekPayload.params.weekEnd, "2026.05.03");
  assert.equal(scheduleWeekPayload.params.year, "2026");
  assert.equal(scheduleWeekPayload.params.week, "18");
  assert.equal(scheduleWeekPayload.weekday, "monday");
  assert.equal(scheduleWeekPayload.frequencyText, "每周一");
  assert.equal(schedulePayload.params.runStrategy, "auto3step");

  const zco019ScheduleCodeLabels = await runInPortal(`
    return [
      formatScheduleTaskTCode({ tCode: "ZCO019", params: { runStrategy: "detail" } }),
      formatScheduleTaskTCode({ tCode: "ZCO019", params: { runStrategy: "summary" } }),
      formatScheduleTaskTCode({ tCode: "ZFI019NL", params: {} })
    ];
  `);
  assert.deepEqual(zco019ScheduleCodeLabels, ["ZCO019-明细", "ZCO019-汇总", "ZFI019NL"]);

  console.log("FRONTEND_DATE_OVERRIDE_PAYLOAD_OK");
})().catch(error => {
  console.error(error);
  process.exitCode = 1;
});
