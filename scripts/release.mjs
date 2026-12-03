#!/usr/bin/env node

import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import {
  access,
  mkdir,
  mkdtemp,
  readFile,
  readlink,
  rm,
  writeFile,
} from "node:fs/promises";
import { tmpdir } from "node:os";
import { basename, dirname, extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { parseArgs } from "node:util";
import { extractReleaseNotes } from "./changelog.mjs";

const appName = "ANY";
const schemeName = "ANY";
const helperExecutableName = "ANYFanControl";
const helperBundleID = "com.lakphy.any.fan-control";
const launchDaemonPlistName = "com.lakphy.any.fan-control.plist";
const minMacOSMajor = 27;
const targetArch = "arm64";
const defaultNotaryProfile = "NOTARY";

const scriptDir = dirname(fileURLToPath(import.meta.url));
const projectRoot = resolve(scriptDir, "..");
const projectYmlPath = join(projectRoot, "project.yml");
const pbxprojPath = join(projectRoot, "ANY.xcodeproj", "project.pbxproj");
const entitlementsPath = join(projectRoot, "ANY", "Resources", "ANY.entitlements");

const help = `Build, sign, notarize, and package a macOS ${minMacOSMajor}+ (${targetArch}) release of ${appName}.

Usage:
  node scripts/release.mjs [options]

Builds a styled DMG, a ZIP archive, release notes, and SHA-256 checksums under
dist/ for GitHub Releases. Developer ID signing and Apple notarization run when
their credentials are configured; otherwise those steps are skipped and the
build is ad-hoc signed.

Options:
  --local                       Accepted for CI. Artifacts are always written
                                locally under dist/; nothing is uploaded
  --output, -o <path>           DMG output path (default: dist/${appName}-<version>-${targetArch}.dmg)
  --signing-identity <name>     Developer ID Application identity selector
                                (or ANY_SIGNING_IDENTITY / APPLE_SIGNING_IDENTITY;
                                omitted means ad-hoc)
  --notary-profile <name>       notarytool keychain profile
                                (default: ${defaultNotaryProfile}; or ANY_NOTARY_PROFILE)
  --build-number <number>       CFBundleVersion override (or ANY_BUILD_NUMBER;
                                default derives a monotonic number from
                                MARKETING_VERSION in project.yml)
  --volume-name <name>          Mounted DMG volume name (default: ${appName})
  --derived-data <path>         Xcode DerivedData path
                                (default: build/release-derived-data)
  --skip-runtime-build          Reuse existing ANY/Resources/DocumentRuntime/*
  --skip-build                  Reuse existing ${appName}.app from DerivedData
  --skip-notarize               Signed DMG without Apple notarization (implies --local)
  --adhoc                       Ad-hoc sign, no notarization (implies --local)
  --help, -h                    Show this help

Environment:
  ANY_SIGNING_IDENTITY          Developer ID Application identity (fallback: APPLE_SIGNING_IDENTITY)
  ANY_NOTARY_PROFILE            notarytool keychain profile (default: ${defaultNotaryProfile})
  ANY_BUILD_NUMBER              CFBundleVersion override

See RELEASING.md for Apple Developer ID signing and notarization setup.
`;

/**
 * Load simple KEY=VALUE entries from a local .env file without overwriting
 * variables already present in process.env.
 * @param {string} envPath
 */
async function loadDotEnv(envPath) {
  let content;
  try {
    content = await readFile(envPath, "utf8");
  } catch {
    return;
  }
  for (const rawLine of content.split(/\r?\n/)) {
    const line = rawLine.trim();
    if (!line || line.startsWith("#")) continue;
    const eqIndex = line.indexOf("=");
    if (eqIndex <= 0) continue;
    const key = line.slice(0, eqIndex).trim();
    if (!key || Object.prototype.hasOwnProperty.call(process.env, key)) continue;
    let value = line.slice(eqIndex + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    process.env[key] = value;
  }
}

await loadDotEnv(join(projectRoot, ".env"));

const { values } = parseArgs({
  args: process.argv.slice(2),
  options: {
    adhoc: { type: "boolean" },
    "build-number": { type: "string" },
    "derived-data": { type: "string" },
    help: { type: "boolean", short: "h" },
    local: { type: "boolean" },
    "notary-profile": { type: "string" },
    output: { type: "string", short: "o" },
    "signing-identity": { type: "string" },
    "skip-build": { type: "boolean" },
    "skip-notarize": { type: "boolean" },
    "skip-runtime-build": { type: "boolean" },
    "volume-name": { type: "string" },
  },
  strict: true,
});

if (values.help) {
  console.log(help);
  process.exit(0);
}

if (process.platform !== "darwin") {
  throw new Error("macOS packaging must run on macOS.");
}

if (process.arch !== targetArch) {
  throw new Error(
    `${appName} only supports Apple Silicon (${targetArch}); current host architecture is ${process.arch}.`,
  );
}

/**
 * @param {string} message
 */
function logStep(message) {
  console.log(`\n==> ${message}`);
}

/**
 * @param {string} cmd
 * @param {string[]} args
 * @param {{ cwd?: string; capture?: boolean; allowFailure?: boolean; env?: NodeJS.ProcessEnv }} [options]
 */
function run(cmd, args, options = {}) {
  const { cwd = projectRoot, capture = false, allowFailure = false, env } = options;
  const result = spawnSync(cmd, args, {
    cwd,
    env: env ?? process.env,
    encoding: "utf8",
    stdio: capture ? ["ignore", "pipe", "pipe"] : "inherit",
  });
  if (result.error) {
    throw result.error;
  }
  if (!allowFailure && result.status !== 0) {
    const detail = capture
      ? `\n${(result.stderr || result.stdout || "").trim()}`
      : "";
    throw new Error(
      `Command failed (exit ${result.status}): ${cmd} ${args.join(" ")}${detail}`,
    );
  }
  return result;
}

/**
 * @param {string} name
 */
function requireTool(name) {
  const result = spawnSync("which", [name], { encoding: "utf8" });
  if (result.status !== 0 || !result.stdout.trim()) {
    throw new Error(`Required tool not found in PATH: ${name}`);
  }
}

/**
 * Resolve MARKETING_VERSION from project.yml and ensure project.pbxproj agrees.
 */
async function resolveProjectVersion() {
  const projectYml = await readFile(projectYmlPath, "utf8");
  const ymlMatch = projectYml.match(/^\s*MARKETING_VERSION:\s*["']?([^"'\s#]+)["']?/m);
  const version = ymlMatch?.[1]?.trim();
  if (!version) {
    throw new Error(`Could not find MARKETING_VERSION in ${projectYmlPath}.`);
  }

  const pbxproj = await readFile(pbxprojPath, "utf8");
  const pbxVersions = new Set(
    Array.from(
      pbxproj.matchAll(/MARKETING_VERSION\s*=\s*["']?([^"';\s]+)["']?\s*;/g),
      (m) => m[1],
    ),
  );
  if (pbxVersions.size > 0 && (!pbxVersions.has(version) || pbxVersions.size > 1)) {
    throw new Error(
      `MARKETING_VERSION mismatch between project.yml (${version}) and ANY.xcodeproj/project.pbxproj (${Array.from(pbxVersions).join(", ")}). Run xcodegen generate or align both files.`,
    );
  }
  return version;
}

/**
 * Monotonic CFBundleVersion derived from semver: major*1_000_000 + minor*1_000 + patch.
 * @param {string} version
 */
function derivedBuildNumber(version) {
  const match = version.match(/^(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?:-|$)/);
  const major = Number(match?.[1]);
  const minor = Number(match?.[2]);
  const patch = Number(match?.[3]);
  if (![major, minor, patch].every(Number.isInteger)) {
    throw new Error(
      `Cannot derive a build number from version "${version}"; pass --build-number.`,
    );
  }
  return String(major * 1_000_000 + minor * 1_000 + patch);
}

/**
 * @param {string} binaryPath
 * @param {string} label
 */
function verifyArm64AndMacOS27(binaryPath, label) {
  const archs = run("lipo", ["-archs", binaryPath], { capture: true }).stdout.trim();
  if (archs !== targetArch) {
    throw new Error(`${label} has architectures "${archs}", expected "${targetArch}" only.`);
  }
  const vtoolOut = run("xcrun", ["vtool", "-show-build", binaryPath], {
    capture: true,
  }).stdout;
  const minosMatch = vtoolOut.match(/\bminos\s+([0-9]+(?:\.[0-9]+)*)/);
  const minos = minosMatch?.[1];
  const minosMajor = Number(minos?.split(".")[0] ?? 0);
  if (!minos || !Number.isInteger(minosMajor) || minosMajor < minMacOSMajor) {
    throw new Error(
      `${label} minimum system version is ${minos ?? "unknown"}; expected macOS ${minMacOSMajor} or newer.`,
    );
  }
  console.log(`  verified ${label}: arch=${archs}, minos=${minos}`);
}

/**
 * @param {string} targetPath
 * @param {string} label
 */
function verifyNoGetTaskAllow(targetPath, label) {
  const result = run("codesign", ["-d", "--entitlements", ":-", targetPath], {
    capture: true,
    allowFailure: true,
  });
  const entitlements = result.stdout ?? "";
  if (entitlements.includes("com.apple.security.get-task-allow")) {
    throw new Error(
      `${label} contains com.apple.security.get-task-allow, which Apple Notarization rejects.`,
    );
  }
}

/**
 * @param {string} appPath
 * @param {string} expectedShortVersion
 * @param {string} expectedBuildNumber
 */
async function verifyAppContents(appPath, expectedShortVersion, expectedBuildNumber) {
  const contentsDir = join(appPath, "Contents");
  const mainBinary = join(contentsDir, "MacOS", appName);
  const helperBinary = join(contentsDir, "MacOS", helperExecutableName);
  const infoPlist = join(contentsDir, "Info.plist");

  const requiredFiles = [
    mainBinary,
    helperBinary,
    join(contentsDir, "Library", "LaunchDaemons", launchDaemonPlistName),
    join(contentsDir, "Resources", "runtime.js"),
    join(contentsDir, "Resources", "kit-reference.md"),
    join(contentsDir, "Resources", "AppIcon.icns"),
    join(contentsDir, "Resources", "Assets.car"),
    join(contentsDir, "Resources", "world-clock-cities.tsv"),
    join(contentsDir, "Resources", "emoji-catalog.tsv"),
    join(contentsDir, "Resources", "country-facts.tsv"),
    join(contentsDir, "Resources", "city-profiles.tsv"),
    infoPlist,
  ];
  for (const file of requiredFiles) {
    await access(file);
  }

  const plistValue = (key) =>
    run("/usr/libexec/PlistBuddy", ["-c", `Print :${key}`, infoPlist], {
      capture: true,
    }).stdout.trim();

  const actualShortVersion = plistValue("CFBundleShortVersionString");
  if (actualShortVersion !== expectedShortVersion) {
    throw new Error(
      `CFBundleShortVersionString is "${actualShortVersion}", expected "${expectedShortVersion}".`,
    );
  }
  const actualBuildNumber = plistValue("CFBundleVersion");
  if (actualBuildNumber !== expectedBuildNumber) {
    throw new Error(
      `CFBundleVersion is "${actualBuildNumber}", expected "${expectedBuildNumber}".`,
    );
  }
  const plistMin = plistValue("LSMinimumSystemVersion");
  const plistMajor = Number(plistMin.split(".")[0] ?? 0);
  if (!Number.isInteger(plistMajor) || plistMajor < minMacOSMajor) {
    throw new Error(
      `LSMinimumSystemVersion is "${plistMin}"; expected macOS ${minMacOSMajor} or newer.`,
    );
  }

  verifyArm64AndMacOS27(mainBinary, `${appName}.app/${appName}`);
  verifyArm64AndMacOS27(helperBinary, `${appName}.app/${helperExecutableName}`);
  console.log(
    `  verified Info.plist: version=${actualShortVersion} (${actualBuildNumber}), LSMinimumSystemVersion=${plistMin}`,
  );
}

/**
 * @param {string} filePath
 */
async function sha256File(filePath) {
  const hash = createHash("sha256");
  hash.update(await readFile(filePath));
  return hash.digest("hex");
}

const skipBuild = values["skip-build"] ?? false;
const skipRuntimeBuild = values["skip-runtime-build"] ?? false;
const skipNotarize = values["skip-notarize"] ?? false;
const localOnly = values.local ?? false;
const configuredSigningIdentity = (
  values["signing-identity"] ??
  process.env.ANY_SIGNING_IDENTITY ??
  process.env.APPLE_SIGNING_IDENTITY ??
  ""
).trim();
let adhoc = values.adhoc ?? false;
const notaryProfile =
  values["notary-profile"] ??
  process.env.ANY_NOTARY_PROFILE ??
  defaultNotaryProfile;
const explicitBuildNumber =
  values["build-number"] ?? process.env.ANY_BUILD_NUMBER;

if (adhoc && values["signing-identity"]) {
  throw new Error("Use either --adhoc or --signing-identity, not both.");
}
if (!adhoc && !configuredSigningIdentity) {
  console.warn(
    "No Developer ID signing identity configured. Ad-hoc signing this build and skipping notarization.",
  );
  adhoc = true;
}

if (explicitBuildNumber && !/^\d+(?:\.\d+){0,2}$/.test(explicitBuildNumber)) {
  throw new Error(
    "--build-number must contain one to three period-separated integers.",
  );
}

const requiredTools = [
  "codesign",
  "create-dmg",
  "diskutil",
  "ditto",
  "lipo",
  "xattr",
  "xcrun",
];
if (!skipBuild) {
  requiredTools.push("xcodebuild");
  if (!skipRuntimeBuild) {
    requiredTools.push("npm");
  }
}
if (!adhoc && !skipNotarize) {
  requiredTools.push("spctl");
}
for (const tool of requiredTools) {
  requireTool(tool);
}

process.chdir(projectRoot);

const version = await resolveProjectVersion();
const shortVersion = version.split("-", 1)[0];
const buildNumber = explicitBuildNumber ?? derivedBuildNumber(version);
const dmgName = `${appName}-${version}-${targetArch}.dmg`;
const zipName = `${appName}-${version}-${targetArch}.zip`;
const notesName = `${appName}-${version}.md`;
const distDir = resolve(projectRoot, "dist");
const outputPath = resolve(projectRoot, values.output ?? join("dist", dmgName));
const volumeName = values["volume-name"] ?? appName;
const derivedDataPath = resolve(
  projectRoot,
  values["derived-data"] ?? join("build", "release-derived-data"),
);

if (extname(outputPath).toLowerCase() !== ".dmg") {
  throw new Error(`Output path must end in .dmg: ${outputPath}`);
}
if (!volumeName.trim() || volumeName.includes("/") || volumeName.length > 27) {
  throw new Error(
    "--volume-name must be non-empty, at most 27 characters, and cannot contain '/'.",
  );
}

const fullRelease = !localOnly && !adhoc && !skipNotarize;
if (!fullRelease) {
  const reason = adhoc ? "--adhoc" : skipNotarize ? "--skip-notarize" : "--local";
  console.log(`Building ${appName} ${version} (${buildNumber}) for macOS ${minMacOSMajor}+ ${targetArch} (${reason}).`);
} else {
  console.log(`Building ${appName} ${version} (${buildNumber}) for macOS ${minMacOSMajor}+ ${targetArch}.`);
}

let temporaryDirectory;
let mountedDmg = false;
let mountDirectory;
const identity = adhoc ? "-" : configuredSigningIdentity;

try {
  if (!skipBuild && !skipRuntimeBuild) {
    logStep("Bundling DocumentRuntime");
    const runtimeDir = join(projectRoot, "Runtime");
    run("npm", ["ci", "--no-audit", "--no-fund"], { cwd: runtimeDir });
    run("npm", ["run", "build"], { cwd: runtimeDir });
  }

  const builtAppPath = join(
    derivedDataPath,
    "Build",
    "Products",
    "Release",
    `${appName}.app`,
  );

  if (!skipBuild) {
    logStep(`Building ${appName}.app (Release, ${targetArch}, macOS ${minMacOSMajor}.0)`);
    run("xcodebuild", [
      "-project",
      "ANY.xcodeproj",
      "-scheme",
      schemeName,
      "-configuration",
      "Release",
      "-destination",
      "generic/platform=macOS",
      "-derivedDataPath",
      derivedDataPath,
      "build",
      `ARCHS=${targetArch}`,
      "ONLY_ACTIVE_ARCH=NO",
      `MACOSX_DEPLOYMENT_TARGET=${minMacOSMajor}.0`,
      `MARKETING_VERSION=${shortVersion}`,
      `CURRENT_PROJECT_VERSION=${buildNumber}`,
      "CODE_SIGNING_ALLOWED=NO",
      "CODE_SIGNING_REQUIRED=NO",
      "CODE_SIGN_IDENTITY=",
      "DEVELOPMENT_TEAM=",
      "ENABLE_HARDENED_RUNTIME=NO",
      "CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO",
    ]);
  } else {
    try {
      await access(builtAppPath);
    } catch {
      throw new Error(
        `Built app not found at ${builtAppPath}. Run without --skip-build first.`,
      );
    }
  }

  temporaryDirectory = await mkdtemp(join(tmpdir(), "any-release-"));
  const stagedApp = join(temporaryDirectory, "app", `${appName}.app`);
  const dmgStagingDir = join(temporaryDirectory, "dmg-root");
  mountDirectory = join(temporaryDirectory, "mount");

  await mkdir(dirname(stagedApp), { recursive: true });
  await mkdir(dmgStagingDir, { recursive: true });
  run("ditto", [builtAppPath, stagedApp]);

  logStep("Verifying built app bundle contents, architecture, and macOS 27 target");
  await verifyAppContents(stagedApp, shortVersion, buildNumber);

  const stagedHelper = join(stagedApp, "Contents", "MacOS", helperExecutableName);
  const stagedIcon = join(stagedApp, "Contents", "Resources", "AppIcon.icns");

  logStep(
    adhoc
      ? "Ad-hoc signing embedded helper and app bundle"
      : `Signing embedded helper and app bundle as ${identity}`,
  );
  run("xattr", ["-cr", stagedApp]);
  if (adhoc) {
    run("codesign", [
      "--force",
      "--identifier",
      helperBundleID,
      "--sign",
      "-",
      stagedHelper,
    ]);
    run("codesign", [
      "--force",
      "--entitlements",
      entitlementsPath,
      "--sign",
      "-",
      stagedApp,
    ]);
  } else {
    run("codesign", [
      "--force",
      "--options",
      "runtime",
      "--timestamp",
      "--identifier",
      helperBundleID,
      "--sign",
      identity,
      stagedHelper,
    ]);
    run("codesign", [
      "--force",
      "--options",
      "runtime",
      "--timestamp",
      "--entitlements",
      entitlementsPath,
      "--sign",
      identity,
      stagedApp,
    ]);
  }

  run("codesign", ["--verify", "--strict", "--verbose=2", stagedHelper]);
  run("codesign", ["--verify", "--deep", "--strict", "--verbose=2", stagedApp]);
  verifyNoGetTaskAllow(stagedHelper, helperExecutableName);
  verifyNoGetTaskAllow(stagedApp, `${appName}.app`);

  if (!adhoc) {
    const readTeamID = (targetPath, label) => {
      const details = run("codesign", ["-dv", targetPath], { capture: true }).stderr;
      const team = details.match(/^TeamIdentifier=(.+)$/m)?.[1]?.trim();
      if (!team || team === "not set") {
        throw new Error(`${label} is missing a valid TeamIdentifier after Developer ID signing.`);
      }
      return team;
    };
    const appTeam = readTeamID(stagedApp, `${appName}.app`);
    const helperTeam = readTeamID(stagedHelper, helperExecutableName);
    if (appTeam !== helperTeam) {
      throw new Error(
        `TeamIdentifier mismatch between ${appName}.app (${appTeam}) and ${helperExecutableName} (${helperTeam}).`,
      );
    }
    console.log(`  verified signing TeamIdentifier matches across app and helper`);
  }

  // Stage into a dedicated folder for create-dmg so the DMG contains only ANY.app + Applications link.
  run("ditto", [stagedApp, join(dmgStagingDir, `${appName}.app`)]);
  await mkdir(dirname(outputPath), { recursive: true });
  await rm(outputPath, { force: true });

  logStep(`Creating styled DMG at ${outputPath}`);
  run("create-dmg", [
    "--volname",
    volumeName,
    "--volicon",
    stagedIcon,
    "--window-pos",
    "200",
    "120",
    "--window-size",
    "660",
    "400",
    "--text-size",
    "13",
    "--icon-size",
    "128",
    "--icon",
    `${appName}.app`,
    "180",
    "178",
    "--hide-extension",
    `${appName}.app`,
    "--app-drop-link",
    "480",
    "178",
    "--filesystem",
    "APFS",
    "--format",
    "ULFO",
    "--no-internet-enable",
    outputPath,
    dmgStagingDir,
  ]);

  logStep(adhoc ? "Ad-hoc signing the DMG" : "Signing the DMG");
  if (adhoc) {
    run("codesign", ["--force", "--sign", "-", outputPath]);
  } else {
    run("codesign", ["--force", "--timestamp", "--sign", identity, outputPath]);
  }
  run("codesign", ["--verify", "--verbose=2", outputPath]);

  logStep("Verifying the DMG contents");
  await mkdir(mountDirectory);
  run("diskutil", [
    "image",
    "attach",
    "--readOnly",
    "--mountOptions",
    "nobrowse",
    "--mountPoint",
    mountDirectory,
    outputPath,
  ]);
  mountedDmg = true;

  const mountedApp = join(mountDirectory, `${appName}.app`);
  const mountedHelper = join(mountedApp, "Contents", "MacOS", helperExecutableName);
  await verifyAppContents(mountedApp, shortVersion, buildNumber);
  await access(join(mountDirectory, ".DS_Store"));
  const applicationsTarget = await readlink(join(mountDirectory, "Applications"));
  if (applicationsTarget !== "/Applications") {
    throw new Error(
      `DMG Applications link points to "${applicationsTarget}", expected "/Applications".`,
    );
  }
  run("codesign", ["--verify", "--strict", "--verbose=2", mountedHelper]);
  run("codesign", ["--verify", "--deep", "--strict", "--verbose=2", mountedApp]);
  verifyNoGetTaskAllow(mountedHelper, `mounted ${helperExecutableName}`);
  verifyNoGetTaskAllow(mountedApp, `mounted ${appName}.app`);

  run("diskutil", ["eject", mountDirectory]);
  mountedDmg = false;

  if (!adhoc && !skipNotarize) {
    logStep("Submitting the DMG for Apple notarization");
    const submitResult = run(
      "xcrun",
      [
        "notarytool",
        "submit",
        outputPath,
        "--keychain-profile",
        notaryProfile,
        "--wait",
        "--output-format",
        "json",
      ],
      { capture: true },
    );
    const parsed = JSON.parse(submitResult.stdout);
    if (parsed.status !== "Accepted") {
      if (parsed.id) {
        console.error(`Fetching notarytool log for submission ${parsed.id}...`);
        run(
          "xcrun",
          ["notarytool", "log", parsed.id, "--keychain-profile", notaryProfile],
          { allowFailure: true },
        );
      }
      throw new Error(
        `Notarization ${parsed.status ?? "failed"}${parsed.id ? ` (${parsed.id})` : ""}: ${parsed.message ?? "see notarytool log above"}`,
      );
    }
    console.log(`Notarization accepted: ${parsed.id ?? "unknown submission"}`);

    logStep("Stapling and assessing the notarized DMG and app");
    run("xcrun", ["stapler", "staple", "-v", outputPath]);
    run("xcrun", ["stapler", "validate", "-v", outputPath]);
    run("spctl", [
      "--assess",
      "--type",
      "open",
      "--context",
      "context:primary-signature",
      "--verbose=2",
      outputPath,
    ]);
    // Notarizing the DMG also notarizes the enclosed app bundle, so staple it too for the ZIP artifact.
    run("xcrun", ["stapler", "staple", "-v", stagedApp]);
    run("xcrun", ["stapler", "validate", "-v", stagedApp]);
    run("spctl", ["--assess", "--type", "execute", "--verbose=2", stagedApp]);
  } else if (adhoc) {
    console.warn(
      "\nCreated an ad-hoc signed DMG. It is suitable for local testing only; Gatekeeper will block it on other Macs and FanControl XPC requires Team ID signing.",
    );
  } else {
    console.warn(
      "\nCreated a Developer ID-signed DMG without notarization. Gatekeeper will reject it on other Macs until it is notarized.",
    );
  }

  await mkdir(distDir, { recursive: true });
  const zipPath = join(distDir, zipName);
  await rm(zipPath, { force: true });
  logStep(`Packaging ${zipName}`);
  run("ditto", ["-c", "-k", "--keepParent", "--norsrc", stagedApp, zipPath]);

  // Write release notes from CHANGELOG.md next to the archives.
  let changelogText = null;
  try {
    changelogText = await readFile(join(projectRoot, "CHANGELOG.md"), "utf8");
  } catch {
    changelogText = null;
  }
  const notes = changelogText ? extractReleaseNotes(changelogText, version) : null;
  const notesContents = `${notes ?? "See CHANGELOG.md for details."}\n`;
  const notesPath = join(distDir, notesName);
  await writeFile(notesPath, notesContents, "utf8");
  console.log(
    notes
      ? `Attached release notes for ${version}.`
      : `No "${version}" section in CHANGELOG.md — attached fallback notes.`,
  );

  // Write SHA-256 checksums for the distributable archives.
  const dmgHash = await sha256File(outputPath);
  const zipHash = await sha256File(zipPath);
  const checksumPath = join(distDir, "SHA256SUMS.txt");
  const checksumLines = [
    `${dmgHash}  ${basename(outputPath)}`,
    `${zipHash}  ${basename(zipPath)}`,
    "",
  ].join("\n");
  await writeFile(checksumPath, checksumLines, "utf8");

  console.log(`\nDMG ready:       ${outputPath}`);
  console.log(`ZIP ready:       ${zipPath}`);
  console.log(`Notes ready:     ${notesPath}`);
  console.log(`Checksums ready: ${checksumPath}`);
} finally {
  if (mountedDmg && mountDirectory) {
    const eject = run("diskutil", ["eject", mountDirectory], {
      capture: true,
      allowFailure: true,
    });
    if (eject.status === 0) {
      mountedDmg = false;
    } else {
      console.warn(`Unable to detach temporary mount at ${mountDirectory}.`);
    }
  }
  if (temporaryDirectory && !mountedDmg) {
    await rm(temporaryDirectory, { force: true, recursive: true });
  } else if (temporaryDirectory) {
    console.warn(`Temporary files retained at ${temporaryDirectory}.`);
  }
}
