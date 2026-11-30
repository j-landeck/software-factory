#!/usr/bin/env bash
# Legt ein neues Factory-Projekt (Pocock-Workflow) auf diesem Server an.
# Als normaler Nutzer ausführen (nicht mit sudo):  /opt/software-factory/scripts/neues-projekt.sh <name>
#
# Macht: privates GitHub-Repo, Klon nach ~/projekte/<name>, kleines Grundgerüst (Node ohne
# Abhängigkeiten, Vorschau läuft sofort), Einrichtung für Matt Pococks Skills, Anbindung an die
# Factory. In Orca eintragen (am PC, in PowerShell):
#   orca repo add --path /home/<nutzer>/projekte/<name> --environment hpserver
set -euo pipefail

NAME="${1:?Aufruf: neues-projekt.sh <name>   (Kleinbuchstaben, Ziffern, Bindestrich)}"
[[ "$NAME" =~ ^[a-z0-9][a-z0-9-]{1,50}$ ]] || { echo "Name bitte nur aus a-z, 0-9 und Bindestrich."; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "Bitte ohne sudo ausführen."; exit 1; }
FACTORY_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OWNER=$(gh api user --jq .login)
REPO="$OWNER/$NAME"
DIR="$HOME/projekte/$NAME"
SKILL=$(find "$HOME/.claude/plugins/cache" -type d -name setup-matt-pocock-skills | head -1)
[ -n "$SKILL" ] || { echo "Plugin mattpocock-skills fehlt."; exit 1; }
[ ! -e "$DIR" ] || { echo "$DIR gibt es schon."; exit 1; }
if gh repo view "$REPO" >/dev/null 2>&1; then echo "Repo $REPO gibt es schon."; exit 1; fi

mkdir -p "$DIR/public" "$DIR/test" "$DIR/docs/agents" "$DIR/.factory"
cd "$DIR"

cat > README.md <<EOF
# $NAME

Projekt der Software Factory. Starten: \`npm start\`, prüfen: \`npm test\`.
EOF
printf 'node_modules/\n.env\n.env.*\n' > .gitignore

cat > package.json <<EOF
{
  "name": "$NAME",
  "private": true,
  "type": "module",
  "scripts": {
    "build": "node --check server.js",
    "start": "node server.js",
    "test": "node --test"
  },
  "engines": { "node": ">=22" }
}
EOF

cat > server.js <<'EOF'
// Kleiner Webserver ohne Abhängigkeiten: liefert die Dateien aus public/.
import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize, sep } from "node:path";
import { fileURLToPath } from "node:url";

const root = fileURLToPath(new URL("./public", import.meta.url));
const types = { ".html": "text/html; charset=utf-8", ".css": "text/css", ".js": "text/javascript", ".json": "application/json", ".svg": "image/svg+xml", ".png": "image/png" };

export const server = createServer(async (req, res) => {
  try {
    const path = decodeURIComponent(new URL(req.url, "http://x").pathname);
    const file = normalize(join(root, path.endsWith("/") ? path + "index.html" : path));
    if (!file.startsWith(root + sep)) throw new Error("outside");
    const body = await readFile(file);
    res.writeHead(200, { "content-type": types[extname(file)] ?? "application/octet-stream" }).end(body);
  } catch {
    res.writeHead(404, { "content-type": "text/plain; charset=utf-8" }).end("Nicht gefunden");
  }
});

if (process.argv[1] === fileURLToPath(import.meta.url)) {
  const i = process.argv.indexOf("-p");
  const port = Number(i > -1 ? process.argv[i + 1] : process.env.PORT || 3000);
  server.listen(port, "0.0.0.0", () => console.log(`läuft auf Port ${port}`));
}
EOF

cat > public/index.html <<EOF
<!DOCTYPE html>
<html lang="de">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>$NAME</title>
</head>
<body>
  <h1>$NAME</h1>
  <p>Hier entsteht etwas.</p>
</body>
</html>
EOF

cat > test/server.test.mjs <<'EOF'
import { test, after } from "node:test";
import assert from "node:assert/strict";
import { server } from "../server.js";

await new Promise((ok) => server.listen(0, ok));
const base = `http://127.0.0.1:${server.address().port}`;
after(() => server.close());

test("Startseite wird ausgeliefert", async () => {
  const res = await fetch(base + "/");
  assert.equal(res.status, 200);
  assert.match(await res.text(), /<h1>/);
});

test("Unbekannte Adresse und Ausbruch aus public/ ergeben 404", async () => {
  assert.equal((await fetch(base + "/gibtsnicht")).status, 404);
  assert.equal((await fetch(base + "/%2e%2e%2fpackage.json")).status, 404);
});
EOF

cat > .factory/setup.json <<'EOF'
{
  "install": "true",
  "dev": "npm start -- -p ${PORT:-3000}",
  "checks": { "build": "npm run build", "test": "npm test" }
}
EOF

cat > docs/stack.md <<'EOF'
# Technik

- **Laufzeit:** Node.js ab 22, bisher ohne Abhängigkeiten.
- **Aufbau:** `server.js` liefert die Dateien aus `public/`. Oberfläche in HTML, CSS und JavaScript.
- **Tests:** `node:test` (`npm test`), Tests unter `test/`.
- **Vorschau:** `npm run build && npm run start -- -p $PORT -H 0.0.0.0`. Der Server lauscht auf `0.0.0.0`.
- **Konventionen:** Texte der Oberfläche auf Deutsch. Neue Abhängigkeiten oder ein Framework nur, wenn
  die Spec es verlangt; dann diese Datei und `.factory/setup.json` mit anpassen.
- **Stack-Packs:** keine
EOF

cp "$SKILL/issue-tracker-github.md" docs/agents/issue-tracker.md
cp "$SKILL/domain.md" docs/agents/domain.md
sed 's/| `ready-for-agent`          | `ready-for-agent`    |/| `ready-for-agent`          | `factory`            |/' \
  "$SKILL/triage-labels.md" > docs/agents/triage-labels.md
grep -q '| `factory` ' docs/agents/triage-labels.md || { echo "Label-Zuordnung nicht gesetzt (Vorlage geändert?)"; exit 1; }
cat > CLAUDE.md <<'EOF'
## Agent skills

### Issue tracker

Issues and specs live in this repo's GitHub Issues (via the `gh` CLI). External PRs are not a triage surface. See `docs/agents/issue-tracker.md`.

### Triage labels

Default vocabulary, except `ready-for-agent` is `factory` (this hands the issue to the Software Factory). See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.
EOF

echo "▶ Prüfen"
npm run --silent build
npm test 2>&1 | grep -E '^. (pass|fail)' || { echo "Tests fehlgeschlagen"; exit 1; }

echo "▶ GitHub-Repo anlegen (privat)"
git init -q -b main
git add -A
git commit -q -m "chore: Projekt angelegt (Software Factory, Pocock-Workflow)"
gh repo create "$REPO" --private --source=. --push >/dev/null

echo "▶ An die Factory anbinden"
sudo "$FACTORY_DIR/scripts/add-repo.sh" "$REPO"
for l in needs-triage needs-info ready-for-human wontfix; do
  gh label create "$l" -R "$REPO" --color ededed --description "Triage" >/dev/null 2>&1 || true
done

echo
echo "Fertig: https://github.com/$REPO"
echo "Ordner: $DIR"
echo "In Orca eintragen (PC, PowerShell): orca repo add --path $DIR --environment hpserver"
