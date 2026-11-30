#!/usr/bin/env bash
# Zweitmeinung von Gemini (Antigravity CLI `agy`) zu Pull Requests der Factory.
#
# Läuft als normaler Nutzer (nicht root), weil `agy` mit dessen Google-Anmeldung arbeitet
# (Abo, kein API-Schlüssel). Sucht offene Issues mit Label `factory:review`, holt den
# zugehörigen PR (Branch factory/<nr>) und schreibt genau einen Kommentar pro Commit-Stand.
#
# Bewusst getrennt vom Runner: Die Factory wertet Kommentare nur im Issue aus und erkennt
# eigene Kommentare an "<!-- software-factory:". Dieser Prüfer schreibt nur in den PR und
# nutzt eine eigene Markierung, kann also keinen Neubau und keinen Statuswechsel auslösen.
#
#   bash scripts/gemini-review.sh            # alle offenen Factory-PRs prüfen
#   GEMINI_REVIEW_DRY=1 bash ...             # nur prüfen und ausgeben, nichts posten
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"
# agy speichert die Anmeldung je nach Umgebung: mit SSH-Variable in einer Datei, sonst im
# Schlüsselbund der Desktop-Sitzung (nach einem Neustart erst nach Desktop-Login entsperrt).
# Der Prüfer nutzt die Datei-Anmeldung (einmalig per SSH mit `agy` angemeldet, 30.11.2026),
# damit er auch ohne Desktop-Login läuft.
export SSH_CONNECTION="${SSH_CONNECTION:-gemini-review local}"

# Arbeitsordner bewusst AUSSERHALB von $HOME: agy darf nur im eigenen Arbeitsbereich schreiben,
# und $HOME steht bei Jonas in agys "trustedWorkspaces". Für den Prüfer wird diese Liste
# pro Aufruf geleert (SETTINGS) — getestet 30.11.2026: Schreiben in $HOME → "Read-only
# file system", Netzwerk → kein DNS, Schreiben im Arbeitsordner → erlaubt.
WORK="/var/tmp/gemini-review-$(id -un)"
SETTINGS='{"trustedWorkspaces":[],"permissions":{"allow":["command(ls)","command(cat)","command(grep)","command(head)","command(tail)","command(wc)","command(find)"]}}'
MAX_TRIES=2
mkdir -p "$WORK"
log() { echo "[gemini-review] $*"; }

command -v agy >/dev/null || { log "agy nicht gefunden"; exit 0; }
command -v gh  >/dev/null || { log "gh nicht gefunden"; exit 0; }
OWNER="${GEMINI_REVIEW_OWNER:-$(gh api user --jq .login 2>/dev/null)}"
[ -n "$OWNER" ] || { log "gh nicht angemeldet"; exit 0; }

LIST=$(gh search issues --owner "$OWNER" --label "factory:review" --state open \
         --json repository,number --jq '.[] | "\(.repository.nameWithOwner) \(.number)"' 2>/dev/null)
[ -n "$LIST" ] || exit 0

while read -r REPO ISSUE; do
  [ -n "$REPO" ] || continue
  PR=$(gh pr list -R "$REPO" --head "factory/$ISSUE" --state open \
         --json number,headRefOid,baseRefName --jq '.[0] // empty | "\(.number) \(.headRefOid) \(.baseRefName)"' </dev/null)
  [ -n "$PR" ] || continue
  read -r PRNR SHA BASE <<<"$PR"
  MARK="<!-- gemini-review:$SHA -->"
  if gh pr view "$PRNR" -R "$REPO" --json comments --jq '.comments[].body' </dev/null | grep -qF "$MARK"; then
    continue
  fi
  TRIES_FILE="$WORK/tries-$SHA"
  TRIES=$(cat "$TRIES_FILE" 2>/dev/null || echo 0)
  if [ "$TRIES" -ge "$MAX_TRIES" ]; then continue; fi
  echo $((TRIES + 1)) > "$TRIES_FILE"

  log "prüfe $REPO PR #$PRNR (Issue #$ISSUE, Stand ${SHA:0:7}, Versuch $((TRIES + 1)))"
  JOB="$WORK/$(echo "$REPO" | tr / _)-$PRNR"
  rm -rf "$JOB" && mkdir -p "$JOB"
  if ! gh repo clone "$REPO" "$JOB/repo" -- --quiet </dev/null >/dev/null 2>&1; then log "Klonen fehlgeschlagen"; continue; fi
  git -C "$JOB/repo" -c credential.helper= -c 'credential.helper=!gh auth git-credential' \
      fetch --quiet origin "pull/$PRNR/head" && git -C "$JOB/repo" checkout --quiet "$SHA" \
    || { log "Checkout fehlgeschlagen"; continue; }

  gh issue view "$ISSUE" -R "$REPO" --json title,body --jq '"# " + .title + "\n\n" + .body' </dev/null > "$JOB/issue.md"
  gh pr view "$PRNR" -R "$REPO" --json title,body --jq '"# " + .title + "\n\n" + .body' </dev/null > "$JOB/pr.md"
  git -C "$JOB/repo" diff --stat "origin/$BASE...$SHA" > "$JOB/diffstat.txt"
  git -C "$JOB/repo" diff "origin/$BASE...$SHA" | head -c 300000 > "$JOB/pr.diff"

  cat > "$JOB/prompt.md" <<EOF
Du bist ein unabhängiger Code-Reviewer und gibst eine Zweitmeinung zu einem Pull Request,
den ein anderer KI-Agent (Claude, "Software Factory") gebaut und selbst abgenommen hat.
Der Mensch, der entscheidet, kann selbst keinen Code lesen. Schreib deshalb klar und auf Deutsch.

Arbeitsverzeichnis: das Repository auf genau dem Stand des PRs (Commit $SHA).
Ändere keine Dateien, committe nichts, pushe nichts, rufe kein gh auf.

Material:
- Auftrag (Issue): $JOB/issue.md
- Beschreibung des PRs (vom bauenden Agenten): $JOB/pr.md
- Geänderte Dateien: $JOB/diffstat.txt
- Vollständiger Diff gegen $BASE: $JOB/pr.diff
Lies den Code im Repository, wo der Diff allein nicht reicht. Prüfe Behauptungen des PRs
(z. B. "Tests grün", "Kriterium erfüllt") am Code, statt ihnen zu glauben.

Antworte genau in diesem Format (Markdown, ohne Einleitung davor):

## 🔎 Zweitmeinung von Gemini
**Empfehlung:** Mergen | Nachbessern | Unklar
**In einem Satz:** <was der PR tut und ob er den Auftrag erfüllt>

### Erfüllt der PR den Auftrag?
<pro Anforderung aus dem Issue: ✅ / ❌ / ❓ mit kurzer Begründung>

### Probleme
<nach Schwere sortiert: **Kritisch** / **Sollte behoben werden** / **Kleinigkeit**,
jeweils mit Datei:Zeile und was konkret passieren kann. "Keine gefunden" ist eine gültige Antwort.>

### Stimmt die Beschreibung des PRs?
<Behauptungen aus pr.md, die du am Code bestätigen oder nicht bestätigen konntest>

### Was ich nicht prüfen konnte
<z. B. nicht ausgeführt, Verhalten im Browser, externe Dienste>
EOF

  OUT="$JOB/review.md"
  ( cd "$JOB/repo" && timeout 1200 agy -p "$(cat "$JOB/prompt.md")" --add-dir "$JOB" \
      --settings "$SETTINGS" --effort high --print-timeout 1100s </dev/null > "$OUT" 2> "$JOB/agy.err" )
  if ! grep -q "Empfehlung" "$OUT"; then
    log "keine verwertbare Antwort (siehe $JOB/agy.err): $(tail -n 2 "$JOB/agy.err" | tr '\n' ' ')"
    continue
  fi
  BODY="$JOB/comment.md"
  {
    echo "$MARK"
    # Lokale Links (file:///var/tmp/...) auf GitHub umbiegen, alles andere als reinen Text lassen
    sed -n '/^## /,$p' "$OUT" \
      | sed -E "s#\]\(file://$JOB/repo/([^)#]*)(\#[^)]*)?\)#](https://github.com/$REPO/blob/$SHA/\1\2)#g" \
      | sed -E 's#\[([^]]*)\]\(file://[^)]*\)#\1#g'
    echo
    echo "---"
    echo "_Automatische Zweitmeinung (Antigravity CLI) zum Stand \`${SHA:0:7}\`. Unabhängig von der Abnahme der Factory, keine Freigabe. Entscheiden und mergen tust du._"
  } > "$BODY"
  if [ -n "${GEMINI_REVIEW_DRY:-}" ]; then cat "$BODY"; continue; fi
  gh pr comment "$PRNR" -R "$REPO" --body-file "$BODY" </dev/null >/dev/null && log "Kommentar gepostet: $REPO PR #$PRNR"
done <<<"$LIST"
