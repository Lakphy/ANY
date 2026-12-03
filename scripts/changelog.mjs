// Pull a single version's notes out of a Keep-a-Changelog-style CHANGELOG.md.

/**
 * The version token from a level-2 heading, or null if it isn't one.
 * Handles `## [0.2.0] - 2026-12-03`, `## 0.2.0`, `## v0.2.0`, etc.
 * @param {string} line
 * @returns {string | null}
 */
function headingVersion(line) {
  const match = line.match(/^##\s+(.+)$/);
  const token = match?.[1]?.trim().split(/\s+/)[0];
  if (!token) return null;
  return token.replace(/^\[|\]$/g, "").replace(/^v/i, "");
}

/**
 * Return the notes body for `version` (without its heading), or null if the
 * changelog has no section for it.
 * @param {string} changelog
 * @param {string} version
 * @returns {string | null}
 */
export function extractReleaseNotes(changelog, version) {
  const lines = changelog.split(/\r?\n/);

  let start = -1;
  for (let i = 0; i < lines.length; i++) {
    if (headingVersion(lines[i] ?? "") === version) {
      start = i + 1;
      break;
    }
  }
  if (start === -1) return null;

  let end = lines.length;
  for (let i = start; i < lines.length; i++) {
    if (/^##\s+/.test(lines[i] ?? "")) {
      end = i;
      break;
    }
  }

  const body = lines.slice(start, end).join("\n").trim();
  return body || null;
}
