//! A small made-up project to try the app on, with branches, a conflict waiting to happen and a server to push to.

use std::path::{Path, PathBuf};

use super::cli::{self, git};
use super::Outcome;

const MINUTE: i64 = 60;
const HOUR: i64 = 60 * MINUTE;
const DAY: i64 = 24 * HOUR;

struct Commit {
    mark: u32,
    branch: &'static str,
    up: &'static [u32],
    who: usize,
    ago: i64,
    message: &'static str,
    files: Vec<(&'static str, String)>,
}

/// Builds the project inside `dir` and returns its folder. One that is already there stays as it is.
pub fn create(dir: &Path, now: i64) -> Outcome<PathBuf> {
    let (work, server) = (dir.join("tidewatch"), dir.join("tidewatch-server.git"));
    if work.join(".git").exists() {
        return Ok(work);
    }
    std::fs::create_dir_all(&work)?;
    std::fs::create_dir_all(&server)?;
    cli::done(git(&work).args(["init", "--quiet", "-b", "main"]), None)?;
    cli::done(git(&server).args(["init", "--quiet", "--bare", "-b", "main"]), None)?;
    let set = |key: &str, value: &str| cli::done(git(&work).args(["config", key, value]), None);
    let known = |key: &str| cli::run(git(&work).args(["config", key]), None).map(|r| r.text());
    if known("user.email")?.is_empty() || known("user.name")?.is_empty() {
        set("user.name", "You")?;
        set("user.email", "you@example.com")?;
    }
    let people = [
        (known("user.name")?, known("user.email")?),
        ("Mara Lindqvist".into(), "mara@example.com".into()),
        ("Tomas Reyes".into(), "tomas@example.com".into()),
        ("Priya Nair".into(), "priya@example.com".into()),
        ("Owen Achebe".into(), "owen@example.com".into()),
    ];

    let mut stream: Vec<u8> = Vec::new();
    let data = |stream: &mut Vec<u8>, text: &str| stream.extend_from_slice(format!("data {}\n{text}\n", text.len()).as_bytes());
    for c in history() {
        let (name, email) = &people[c.who];
        let at = now - c.ago;
        stream.extend_from_slice(format!("commit refs/heads/{}\nmark :{}\nauthor {name} <{email}> {at} +0000\ncommitter {name} <{email}> {at} +0000\n", c.branch, c.mark).as_bytes());
        data(&mut stream, c.message);
        for (i, up) in c.up.iter().enumerate() {
            stream.extend_from_slice(format!("{} :{up}\n", if i == 0 { "from" } else { "merge" }).as_bytes());
        }
        for (path, text) in &c.files {
            stream.extend_from_slice(format!("M 100644 inline {path}\n").as_bytes());
            data(&mut stream, text);
        }
        stream.push(b'\n');
    }
    stream.extend_from_slice(b"reset refs/tags/v2.4\nfrom :4\n\ndone\n");
    cli::done(git(&work).args(["fast-import", "--quiet", "--done"]), Some(&stream))?;

    cli::done(git(&work).args(["remote", "add", "origin"]).arg(&server), None)?;
    cli::done(git(&work).args(["push", "--quiet", "origin", "main", "offline-tables", "moon-phase-fix", "storm-alerts~1:refs/heads/storm-alerts", "v2.4"]), None)?;
    cli::done(git(&work).args(["remote", "set-head", "origin", "main"]), None)?;
    for name in ["main", "offline-tables", "moon-phase-fix", "storm-alerts"] {
        cli::done(git(&work).args(["branch", "--quiet", &format!("--set-upstream-to=origin/{name}"), name]), None)?;
    }
    cli::done(git(&work).args(["symbolic-ref", "HEAD", "refs/heads/storm-alerts"]), None)?;
    cli::done(git(&work).args(["reset", "--quiet", "--hard"]), None)?;
    for (path, text) in edits() {
        std::fs::write(work.join(path), text)?;
    }
    Ok(work)
}

/// The changes that wait to be committed.
fn edits() -> Vec<(&'static str, String)> {
    vec![
        (
            "src/chart/curve.ts",
            CURVE_FAST
                .replace("import { drawLabels }", "import { drawGusts } from \"./gusts\";\nimport { drawLabels }")
                .replace("(ctx, points) {\n", "(ctx, points, wind) {\n  const rough = wind.some((gust) => gust.knots > 27);\n")
                .replace("= LINE.calm;", "= rough ? LINE.rough : LINE.calm;")
                .replace("  drawLabels(ctx, points);", "  drawGusts(ctx, path, wind);\n  drawLabels(ctx, points, { avoid: wind });"),
        ),
        (
            "src/chart/gusts.ts",
            "const DANGER_KNOTS = 34;\n\nexport function drawGusts(ctx, path, wind) {\n  for (const gust of wind) {\n    if (gust.knots < DANGER_KNOTS) continue;\n    const at = pointOnPath(path, gust.time);\n    ctx.fillStyle = \"#ff5236\";\n    ctx.fillRect(at.x - 2, 0, 4, at.y);\n  }\n}\n".into(),
        ),
        ("src/alerts/sounds.ts", SOUNDS.replace("bell.wav", "foghorn.wav").replace("quietHours: true", "quietHours: false")),
        ("notes.txt", "ask Mara where the pier sensor lives\ntry a foghorn instead of a bell\nlunch with Owen on Tuesday\n".into()),
    ]
}

#[rustfmt::skip]
fn history() -> Vec<Commit> {
    let (you, mara, tomas, priya, owen) = (0, 1, 2, 3, 4);
    let c = |mark, branch, up, who, ago, message, files| Commit { mark, branch, up, who, ago, message, files };
    let schedule_main = SCHEDULE
        .replace("LEAD_MINUTES = 15", "LEAD_MINUTES = settings.lead ?? 30")
        .replace("LEAD_MINUTES),\n", "LEAD_MINUTES),\n      unit: settings.depthUnit,\n");
    let schedule_storm = SCHEDULE
        .replace("wind\";\n\n", "wind\";\nimport { SOUNDS } from \"./sounds\";\n\n")
        .replace("LEAD_MINUTES = 15", "LEAD_MINUTES = 40")
        .replace("LEAD_MINUTES),\n", "LEAD_MINUTES),\n      sound: SOUNDS.storm,\n");
    let moon_fixed = MOON.replace("Math.floor(age)", "Math.floor(age + 0.5)");
    let harbours = "const byName = (a, b) => a.name.localeCompare(b.name);\n\nconst pinnedFirst = (then) => (a, b) => Number(b.pinned) - Number(a.pinned) || then(a, b);\n\nexport function Harbours({ harbours, open }) {\n  const shown = harbours.sort(byName);\n  return (\n    <Screen>\n      <Title>Harbours</Title>\n      {shown.map((h) => (\n        <Row key={h.id} onPress={() => open(h)}>\n          <Name>{h.name}</Name>\n          <Tide of={h} />\n        </Row>\n      ))}\n    </Screen>\n  );\n}\n";
    let package = "{\n  \"private\": true,\n  \"name\": \"tidewatch\",\n  \"version\": \"2.3.1\",\n  \"type\": \"module\",\n  \"scripts\": {\n    \"test\": \"node --test\"\n  }\n}\n";
    let portuguese = "{\n  \"title\": \"Marés\",\n  \"harbour\": \"porto\",\n  \"settings\": \"definições\",\n  \"language\": \"idioma\",\n  \"wind\": \"vento\",\n  \"gust\": \"rajada\",\n  \"moon\": \"lua\",\n  \"now\": \"agora\",\n  \"today\": \"hoje\",\n  \"high\": \"maré alta\",\n  \"low\": \"low tide\",\n  \"storm\": \"tempestade\"\n}\n";
    let start = "import { openDatabase } from \"../store/database\";\nimport { downloadTables } from \"../store/download\";\nimport { nearestHarbours } from \"../harbours\";\nimport { showHome } from \"../screens/Home\";\n\nconst isFirstLaunch = async () => !(await localStorage.getItem(\"seen\"));\n\n// Everything that has to happen before the first screen.\nexport async function start() {\n  await openDatabase();\n  showHome();\n}\n";
    vec![
        c(1, "main", &[], mara, 21 * DAY, "Start with the tides of one harbour", vec![
            ("README.md", "# Tidewatch\n\nTells harbour crews when the water turns.\n\nThis is a made-up project to try Merganser on. Its server is the folder next to it,\nso you can commit, merge, push and break things as much as you like.\n".into()),
            (".gitignore", "node_modules/\n*.log\n".into()),
            ("package.json", package.into()),
            ("locales/pt.json", portuguese.into()),
            ("src/time.ts", "export function minutesBefore(time, minutes) {\n  return new Date(time.getTime() - minutes * 60_000);\n}\n".into()),
            ("src/wind.ts", "export function strongestGust(wind) {\n  return wind.reduce((a, b) => (b.knots > a.knots ? b : a));\n}\n".into()),
            ("src/units.ts", "const feet = (m) => Math.round(m * 3.28084);\n\nexport const depth = (m) => m.toFixed(1) + \" m\";\n".into()),
            ("src/moon.ts", MOON.into()),
            ("src/app/start.ts", start.into()),
            ("src/alerts/schedule.ts", SCHEDULE.into()),
            ("src/alerts/sounds.ts", SOUNDS.into()),
            ("src/chart/cache.ts", "const paths = new WeakMap();\n\nexport function cached(points, make) {\n  if (!paths.has(points)) paths.set(points, make());\n  return paths.get(points);\n}\n\nexport const toPath = (points) => new Path2D(points.map((p, i) => `${i ? \"L\" : \"M\"}${p.x} ${p.y}`).join(\"\"));\n".into()),
            ("src/chart/curve.ts", CURVE_FAST.replace("import { cached, toPath } from \"./cache\";", "import { x, y } from \"./scale\";").replace("  const path = cached(points, () => toPath(points));\n", "  for (const p of points) ctx.lineTo(x(p), y(p));\n").replace("ctx.stroke(path)", "ctx.stroke()")),
            ("src/chart/labels.ts", "export function drawLabels(ctx, points, { avoid = [] } = {}) {\n  for (const p of points.filter((p) => p.turning && !avoid.includes(p.time))) {\n    ctx.fillText(p.name, p.x, p.y - 8);\n  }\n}\n".into()),
            ("src/screens/Harbours.tsx", harbours.into()),
            ("src/screens/Settings.tsx", SETTINGS.into()),
            ("src/store/tables.ts", "const tables = new Map();\n\nexport const get = (id) => tables.get(id);\n\nexport function save(table) {\n  tables.set(table.id, table);\n}\n".into()),
            ("test/moon.test.ts", "import { expect, test } from \"./run\";\nimport { phase } from \"../src/moon\";\n\ntest(\"full moon lands on the right day\", () => expect(phase(\"2026-11-24\")).toBe(\"full moon\"));\n".into()),
            ("test/schedule.test.ts", TEST.into()),
        ]),
        c(2, "main", &[1], mara, 8 * DAY, "Say low tide in Portuguese", vec![("locales/pt.json", portuguese.replace("low tide", "maré baixa"))]),
        c(3, "main", &[2], tomas, 6 * DAY + 3 * HOUR, "Pin a favourite harbour to the top", vec![("src/screens/Harbours.tsx", harbours.replace("sort(byName)", "sort(pinnedFirst(byName))"))]),
        c(4, "main", &[3], mara, 5 * DAY + 2 * HOUR, "Release 2.4", vec![("package.json", package.replace("2.3.1", "2.4.0"))]),
        c(5, "offline-tables", &[4], priya, 4 * DAY + 3 * HOUR, "Keep tide tables in SQLite", vec![("src/store/tables.ts", TABLES.into())]),
        c(6, "moon-phase-fix", &[4], owen, 3 * DAY + 4 * HOUR, "Add a failing test for the new moon", vec![("test/moon.test.ts", "import { expect, test } from \"./run\";\nimport { phase } from \"../src/moon\";\n\ntest(\"full moon lands on the right day\", () => expect(phase(\"2026-11-24\")).toBe(\"full moon\"));\n\ntest(\"new moon lands on the right day\", () => {\n  expect(phase(\"2026-12-09\")).toBe(\"new moon\");\n});\n".into())]),
        c(7, "main", &[4], mara, 3 * DAY + 2 * HOUR, "Draw the tide curve three times faster\n\nThe path is built once and kept until the points change. On the oldest phone\nin the harbour a frame went from 21 ms to 7 ms.", vec![("src/chart/curve.ts", CURVE_FAST.into())]),
        c(8, "storm-alerts", &[7], you, 2 * DAY + 5 * HOUR, "Add the storm alert screen", vec![("src/screens/Storm.tsx", "export function Storm({ alert }) {\n  return (\n    <Screen tone=\"urgent\">\n      <Title>{alert.title}</Title>\n      <Countdown to={alert.at} />\n    </Screen>\n  );\n}\n".into())]),
        c(9, "offline-tables", &[5], priya, 2 * DAY + 3 * HOUR, "Download tide tables on first launch", vec![("src/app/start.ts", start.replace("  showHome", "  if (await isFirstLaunch()) {\n    await downloadTables(nearestHarbours(5));\n  }\n  showHome"))]),
        c(10, "moon-phase-fix", &[6], owen, 28 * HOUR, "Fix the moon phase being a day late", vec![("src/moon.ts", moon_fixed.clone())]),
        c(11, "main", &[7, 10], tomas, 27 * HOUR, "Merge moon-phase-fix", vec![("src/moon.ts", moon_fixed), ("test/moon.test.ts", "import { expect, test } from \"./run\";\nimport { phase } from \"../src/moon\";\n\ntest(\"full moon lands on the right day\", () => expect(phase(\"2026-11-24\")).toBe(\"full moon\"));\n\ntest(\"new moon lands on the right day\", () => {\n  expect(phase(\"2026-12-09\")).toBe(\"new moon\");\n});\n".into())]),
        c(12, "storm-alerts", &[8], you, 26 * HOUR, "Read gusts from the pier sensor", vec![("src/sensors/pier.ts", "export async function readGusts(pier) {\n  const res = await fetch(pier.url + \"/wind?last=60\");\n  const rows = await res.json();\n  return rows.map((r) => ({ time: r.t, knots: r.gust }));\n}\n".into())]),
        c(13, "offline-tables", &[9], priya, 3 * HOUR + 10 * MINUTE, "Fit 30 days of tables on the phone", vec![("src/store/tables.ts", TABLES.replace("KEEP_DAYS = 7", "KEEP_DAYS = 30").replace("table.id, table)", "table.id, pack(table))"))]),
        c(14, "main", &[11], tomas, 68 * MINUTE, "Show harbour depth in metres or feet", vec![
            ("src/units.ts", "const feet = (m) => Math.round(m * 3.28084);\n\nexport function depth(metres, unit) {\n  if (unit === \"ft\") return feet(metres) + \" ft\";\n  return metres.toFixed(1) + \" m\";\n}\n".into()),
            ("src/screens/Settings.tsx", SETTINGS.replace("      <Choice name=\"lead\"", "      <Choice name=\"depth unit\" of={[\"m\", \"ft\"]} />\n      <Choice name=\"lead\"")),
            ("src/alerts/schedule.ts", schedule_main),
        ]),
        c(15, "storm-alerts", &[12], you, 12 * MINUTE, "Warn crews 40 minutes before the tide turns", vec![
            ("src/alerts/schedule.ts", schedule_storm),
            ("test/schedule.test.ts", TEST.replace("05:45", "05:20")),
        ]),
    ]
}

const SCHEDULE: &str = "import { minutesBefore } from \"../time\";
import { strongestGust } from \"../wind\";

export function scheduleAlerts(tides, wind, settings) {
  const LEAD_MINUTES = 15;
  const peak = strongestGust(wind);
  return tides
    .filter((t) => t.low < peak.time)
    .map((t) => ({
      at: minutesBefore(t.low, LEAD_MINUTES),
      crew: t.harbour.onDuty,
    }));
}
";

const SOUNDS: &str = "import { preload } from \"../audio\";

// Short sounds only: a deck is a noisy place.
export const SOUNDS = {
  storm: \"bell.wav\",
  tide: \"splash.wav\",
  quietHours: true,
};

preload(SOUNDS.storm, SOUNDS.tide);
";

const CURVE_FAST: &str = "import { cached, toPath } from \"./cache\";
import { drawLabels } from \"./labels\";

const LINE = { calm: 2, rough: 3 };

export function drawCurve(ctx, points) {
  const path = cached(points, () => toPath(points));
  ctx.lineWidth = LINE.calm;
  ctx.stroke(path);
  drawLabels(ctx, points);
}
";

const TABLES: &str = "import { openStore } from \"./sqlite\";

const db = await openStore(\"tables.sqlite\");

const KEEP_DAYS = 7;

export const get = (id) => db.get(id);

export async function save(table) {
  await db.put(table.id, table);
  await dropOlderThan(KEEP_DAYS);
}
";

const MOON: &str = "const NEW_MOON = Date.UTC(2000, 0, 6, 18, 14);
const MONTH = 29.530588;
const DAY = 86_400_000;

const NAMES = [\"new moon\", \"waxing crescent\", \"first quarter\", \"waxing gibbous\", \"full moon\", \"waning gibbous\", \"last quarter\", \"waning crescent\"];

function daysSinceNewMoon(date) {
  return ((Date.parse(date) - NEW_MOON) / DAY) % MONTH;
}

// Which of the eight names fits the night of `date`.
export function phase(date) {
  const age = daysSinceNewMoon(date);
  const day = Math.floor(age);
  return NAMES[Math.floor(day / 3.7) % 8];
}
";

const SETTINGS: &str = "import { Choice, Screen, Title } from \"../ui\";
import { LANGUAGES } from \"../locales\";

export function Settings() {
  return (
    <Screen>
      <Title>Settings</Title>
      <Choice name=\"language\" of={LANGUAGES} />
      <Choice name=\"lead\" of={[15, 30, 40, 60]} />
    </Screen>
  );
}
";

const TEST: &str = "import { expect, test } from \"./run\";
import { scheduleAlerts } from \"../src/alerts/schedule\";

const harbour = { name: \"Leixões\", onDuty: \"night crew\" };
const tides = [{ low: at(\"06:00\"), harbour }];
const wind = [{ time: at(\"07:30\"), knots: 41 }];

const [first] = scheduleAlerts(tides, wind, {});

test(\"the crew hears about it in time\", () => {
  expect(first.at).toBe(\"05:45\");
});
";
