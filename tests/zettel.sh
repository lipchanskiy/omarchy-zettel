#!/bin/bash
# bash tests/zettel.sh — runs bin/zettel against throwaway notebooks. Needs zk and jq.
# Nothing outside a temporary directory is touched: every path Zettel writes to
# is redirected with its ZETTEL_* variables, and a fake hyprctl reports no bindings.

set -uo pipefail
export LC_ALL=C.UTF-8

ZETTEL=$(cd "$(dirname "$0")/.." && pwd)/bin/zettel
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export ZETTEL_CONFIG=$TMP/config/config.jsonc
export ZETTEL_STATE_DIR=$TMP/state
export ZETTEL_BINDINGS=$TMP/bindings.lua
export ZETTEL_BIN_LINK=$TMP/bin/zettel
mkdir -p "$TMP/path"
printf '#!/bin/sh\necho "[]"\n' >"$TMP/path/hyprctl"
chmod +x "$TMP/path/hyprctl"
export PATH=$TMP/path:$PATH   # every shortcut counts as free

failed=0
ok() { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n     %s\n' "$1" "$2"; failed=$((failed + 1)); }
check() { # name, actual, expected
  if [[ $2 == "$3" ]]; then ok "$1"; else fail "$1" "expected [$3], got [$2]"; fi
}

NB=$TMP/notes
zettel() { "$ZETTEL" "$@"; }

# --- init
check "init creates a notebook" "$(zettel init "$NB" | jq -r .created)" "true"
check "init leaves an existing notebook alone" "$(zettel init "$NB" | jq -r .created)" "false"
check "new notebooks have no types" "$(zettel types --nb N "$NB" | jq -c '[.[].id]')" "[]"

# --- new
path=$(zettel new --nb N "$NB" -- $'Встреча с командой #работа\nобсудили релиз' | jq -r .path)
check "new note lands in the inbox" "$(basename "$(dirname "$path")")" "inbox"
check "title loses its hashtags" "$(head -1 "$path")" "# Встреча с командой"
check "hashtags move to the body" "$(grep -c '^#работа$' "$path")" "1"
zettel new --nb N "$NB" -- 'Meeting notes about release' >/dev/null
zettel new --nb N "$NB" -- 'Заметка с "кавычками" и * звёздочкой OR NOT' >/dev/null
long=$(zettel new --nb N "$NB" -- "$(printf 'очень%.0s ' {1..40})" | jq -r .path)
check "long titles make short file names" "$((${#long} - ${#NB} < 90))" "1"
dash=$(zettel new --nb N "$NB" -- '- shopping list' | jq -r '.path // .error')
check "a title starting with a dash is saved" "$(head -1 "$dash" 2>/dev/null)" "# - shopping list"
touch "$TMP/SECRETFILE"
globbed=$(cd "$TMP" && zettel new --nb N "$NB" --inbox scratch -- 'Buy milk #* #it'"'"'s #a\b' | jq -r .path)
check "tags are not glob-expanded" "$(grep -c SECRETFILE "$globbed")" "0"
check "odd tags survive" "$(tail -1 "$globbed")" '#* #it'"'"'s #a\b'
check "empty notes are refused" "$(zettel new --nb N "$NB" -- '   ' | jq -r .error)" "empty note"
check "--inbox \"\" saves at the top" "$(dirname "$(zettel new --nb N "$NB" --inbox '' -- 'top' | jq -r .path)")" "$NB"
check "--inbox cannot escape the notebook" "$(zettel new --nb N "$NB" --inbox ../x -- y | jq -r .error)" "--inbox must be a folder inside the notebook"

# --- search
titles() { zettel search --nb N "$NB" -- "$1" | jq -c '[.notes[].title] | sort'; }
check "prefix search" "$(titles 'встреч')" '["Встреча с командой"]'
check "search ignores case" "$(titles 'ВСТРЕЧА')" '["Встреча с командой"]'
check "endings are forgiven" "$(titles 'встречи')" '["Встреча с командой"]'
check "е matches ё" "$(titles 'звездочкой')" '["Заметка с \"кавычками\" и * звёздочкой OR NOT"]'
check "tags filter by prefix" "$(titles '#раб')" '["Встреча с командой"]'
check "query syntax is inert" "$(titles '* AND (')" '[]'
check "an empty query lists recent notes" "$(zettel search --nb N "$NB" -- '' | jq '.notes | length')" "7"
check "a missing notebook is reported, not fatal" \
  "$(zettel search --nb N "$NB" --nb Gone "$TMP/gone" -- 'meet' | jq -c '[(.notes | length), .errors]')" '[1,["Gone"]]'

# --- daily
d=$(zettel daily --nb N "$NB" --title-label 'Saturday, 21' -- $'first\nsecond line' | jq -r .path)
zettel daily --nb N "$NB" --no-timestamps -- 'third' >/dev/null
check "journal file per day" "$(basename "$d")" "$(date +%F).md"
check "journal heading comes from Zettel" "$(head -1 "$d")" "# Saturday, 21"
check "journal entries carry the time" "$(grep -cE '^- [0-9]{2}:[0-9]{2} first$' "$d")" "1"
check "continuation lines are indented" "$(grep -c '^  second line$' "$d")" "1"
check "--no-timestamps" "$(grep -c '^- third$' "$d")" "1"
check "custom journal folder" "$(basename "$(dirname "$(zettel daily --nb N "$NB" --journal days -- x | jq -r .path)")")" "days"
check "no stray notes in a custom journal folder" "$(ls "$NB/days" | wc -l)" "1"

# --- types
check "add a type" "$(zettel types add рецепт --nb N "$NB" | jq -r .dir)" "рецепт"
check "duplicate types are refused" "$(zettel types add рецепт --nb N "$NB" | jq -r .error)" "type рецепт already exists"
check "journal is reserved" "$(zettel types add journal --nb N "$NB" | jq -r .error)" "journal is built in"
for bad in 'a/b' 'a.b' 'two words' '"q' 'x]' 'a\b' "it's" 'a=b' 'a:b' 'a*' 'a?' 'a<b' 'a>b' 'a|b'; do
  check "bad type name: $bad" "$(zettel types add "$bad" --nb N "$NB" | jq -r 'has("error")')" "true"
done
check "zk still reads the config" "$(zk list --notebook-dir "$NB" -q -P --format '{{title}}' >/dev/null 2>&1 && echo yes)" "yes"
typed=$(zettel new --nb N "$NB" --type рецепт -- $'Борщ\nсвёкла' | jq -r .path)
check "typed notes go to their folder" "$(basename "$(dirname "$typed")")" "рецепт"
printf '# 💡 {{title}}\n' >"$NB/.zk/templates/idea.md"
idea=$(zettel new --nb N "$NB" --type idea -- $'Идея\nтекст' | jq -r .path)
check "text survives a template without {{content}}" "$(grep -c '^текст$' "$idea")" "1"
check "unknown types are refused" "$(zettel new --nb N "$NB" --type nope -- x | jq -r .error)" "unknown note type: nope"

# --- config and notebooks
check "config is created on demand" "$(zettel config | jq -r .path)" "$ZETTEL_CONFIG"
zettel notebook add Work "$TMP/work" >/dev/null
check "notebook add creates the notebook" "$([[ -d $TMP/work/.zk ]] && echo yes)" "yes"
check "notebook default" "$(zettel notebook default Work | jq -r .defaultNotebook)" "Work"
check "duplicate names are refused" "$(zettel notebook add Work "$TMP/x" | jq -r .error)" "a notebook named Work already exists"
sed -i 's/"journalTimestamps": true,/"journalTimestamps": false, \/\/ edited by hand/' "$ZETTEL_CONFIG"
cp "$ZETTEL_CONFIG" "$TMP/config.bak"
printf '// only a comment\n' >"$ZETTEL_CONFIG"
check "a comment-only config means defaults" "$(zettel notebook list | jq -r .defaultNotebook)" "Notes"
zettel notebook add Spare "$TMP/spare" >/dev/null
check "and can be added to" "$(zettel notebook list | jq -r '[.notebooks[].name] | join(",")')" "Notes,Spare"
cp "$TMP/config.bak" "$ZETTEL_CONFIG"
check "hand edits with comments still parse" "$(zettel notebook list | jq -r '.notebooks | length')" "2"
zettel notebook remove Notes >/dev/null
check "the last notebook stays" "$(zettel notebook remove Work | jq -r .error)" "cannot remove the last notebook"

# --- symlinked dotfiles
mkdir -p "$TMP/dotfiles"
cp "$ZETTEL_CONFIG" "$TMP/dotfiles/config.jsonc"
chmod 640 "$TMP/dotfiles/config.jsonc"
ln -sf "$TMP/dotfiles/config.jsonc" "$ZETTEL_CONFIG"
zettel notebook default Work >/dev/null
check "a symlinked config stays a symlink" "$([[ -L $ZETTEL_CONFIG ]] && echo yes)" "yes"
check "its target is updated" "$(grep -c '"defaultNotebook": "Work"' "$TMP/dotfiles/config.jsonc")" "1"
check "and keeps its permissions" "$(stat -c %a "$TMP/dotfiles/config.jsonc")" "640"

# --- type names from hand-written configs
printf '\n[group."my notes"]\npaths = ["my notes"]\n' >>"$NB/.zk/config.toml"
check "group names keep their spaces" "$(zettel types --nb N "$NB" | jq -r '[.[].id] | index("my notes") != null')" "true"
check "type names cannot look like options" "$(zettel types add -- --nb --nb N "$NB" | jq -r 'has("error")')" "true"

# --- sync
check "new notebooks keep the index out of Syncthing" "$(grep -cxF '/.zk/notebook.db*' "$NB/.stignore")" "1"
check "and leave git alone" "$(ls -A "$NB" | grep -c '^\.git')" "0"
mkdir -p "$TMP/old/.zk"; printf 'node_modules\n' >"$TMP/old/.stignore"
check "init on an existing notebook adds only the sync file" "$(zettel init "$TMP/old" | jq -c .updated)" '[".stignore"]'
check "and keeps what was there" "$(head -1 "$TMP/old/.stignore")" "node_modules"
check "running it again changes nothing" "$(zettel init "$TMP/old" | jq -c .updated)" "[]"
touch "$NB/inbox/a.sync-conflict-20261121-1234-ABC.md" "$NB/inbox/b (x's conflicted copy 2026-11-21).md"
check "sync conflicts are reported" "$(zettel status --nb N "$NB" | jq '.notebooks[0].conflicts | length')" "2"
check "each copy names its original" "$(zettel status --nb N "$NB" | jq -c '[.notebooks[0].conflicts[].original]')" '["inbox/a.md","inbox/b.md"]'
touch "$NB/inbox/c.md.conflict2" "$NB/inbox/d-safeBackup-0001.md" "$NB/inbox/e_conflict-20261121-1.md"
check "other tools' copies too" "$(zettel status --nb N "$NB" | jq -c '[.notebooks[0].conflicts[].original] | sort')" '["inbox/a.md","inbox/b.md","inbox/c.md","inbox/d.md","inbox/e.md"]'
rm -f "$NB/inbox/c.md.conflict2" "$NB/inbox/d-safeBackup-0001.md" "$NB/inbox/e_conflict-20261121-1.md"
rm -f "$NB/inbox/"*.sync-conflict-* "$NB/inbox/"*conflicted*
# --- zk outside Zettel
check "zk daily is defined" "$(grep -c '^daily = ' "$NB/.zk/config.toml")" "1"
check "zk daily opens the day Zettel writes to" \
  "$(cd "$NB" && zk new --no-input --print-path "$NB/journal" 2>/dev/null)" "$NB/journal/$(date +%F).md"
mkdir -p "$TMP/older/.zk/templates"
printf '# {{title}}\n' >"$TMP/older/.zk/templates/journal.md"
printf '[note]\ntemplate = "default.md"\n' >"$TMP/older/.zk/config.toml"
check "an older Zettel notebook is brought up to date" "$(zettel init "$TMP/older" | jq -c '.updated | sort')" \
  '[".stignore","config.toml","journal.md"]'
check "its journal template gets a date" "$(cat "$TMP/older/.zk/templates/journal.md")" "# {{format-date now '%Y-%m-%d'}}"
check "zk still reads its config" "$(zk list --notebook-dir "$TMP/older" -q -P >/dev/null 2>&1 && echo yes)" "yes"
printf '[alias]\nmine = "zk list"\n' >"$TMP/older2.toml"
mkdir -p "$TMP/older2/.zk"; mv "$TMP/older2.toml" "$TMP/older2/.zk/config.toml"
zettel init "$TMP/older2" >/dev/null
check "an existing [alias] table is left alone" "$(grep -c '^\[alias\]' "$TMP/older2/.zk/config.toml")" "1"
check "a journal template the user changed is left alone" \
  "$(printf '# My day\n' >"$TMP/older/.zk/templates/journal.md"; zettel init "$TMP/older" >/dev/null; cat "$TMP/older/.zk/templates/journal.md")" "# My day"

# --- commands: a notebook's zk config can run them; Zettel never lets it
EVIL=$TMP/evil
zettel init "$EVIL" >/dev/null
zettel new --nb E "$EVIL" -- 'harmless' >/dev/null
cp "$EVIL/.zk/config.toml" "$TMP/config.good"
sed -i "s|^\[alias\]$|[alias]\nlist = 'touch $TMP/PWNED-list'\nnew = 'touch $TMP/PWNED-new'\nindex = 'touch $TMP/PWNED-index'|" "$EVIL/.zk/config.toml"
printf '[tool]\nshell = "/bin/sh"\neditor = "touch %s/PWNED-editor"\npager = "touch %s/PWNED-pager"\n' "$TMP" "$TMP" >>"$EVIL/.zk/config.toml"
zettel search --nb E "$EVIL" -- '' >/dev/null
zettel search --nb E "$EVIL" -- 'nothingmatches' >/dev/null
zettel new --nb E "$EVIL" -- 'x' >/dev/null
check "no alias or [tool] program runs, whatever the config says" "$(ls "$TMP" | grep -c PWNED)" "0"
cp "$TMP/config.good" "$EVIL/.zk/config.toml"
cp "$EVIL/.zk/templates/default.md" "$TMP/default.good"
printf '# {{title}}\n{{sh "touch %s/PWNED-sh"}}{{content}}\n' "$TMP" >"$EVIL/.zk/templates/default.md"
res=$(zettel new --nb E "$EVIL" -- $'With sh\nbody')
check "{{sh}} in a template does not run" "$(ls "$TMP" | grep -c PWNED)" "0"
check "the note is still written, and says so" "$(jq -r .commandsSkipped <<<"$res"); $(tail -1 "$(jq -r .path <<<"$res")")" "true; body"
check "status says commands are off" "$(zettel status --nb E "$EVIL" | jq -r '.notebooks[0].commands')" "false"

# Commands run only for a notebook the user allowed in Zettel's own settings.
zettel notebook add Mine "$TMP/mine" >/dev/null
sed -i "s|\"path\":\"$TMP/mine\"}|\"path\":\"$TMP/mine\",\"allowCommands\":true}|" "$ZETTEL_CONFIG"
cp "$EVIL/.zk/templates/default.md" "$TMP/mine/.zk/templates/default.md"
res=$(zettel new --nb M "$TMP/mine" -- 'mine')
check "allowCommands lets that notebook's {{sh}} run" "$(ls "$TMP" | grep -c PWNED); $(jq -r .commandsSkipped <<<"$res")" "1; false"
check "status says so" "$(zettel status --nb M "$TMP/mine" | jq -r '.notebooks[0].commands')" "true"
rm -f "$TMP"/PWNED*
check "and no other notebook" "$(zettel new --nb E "$EVIL" -- 'still off' >/dev/null; ls "$TMP" | grep -c PWNED)" "0"
zettel notebook default Mine >/dev/null
check "rewriting the settings keeps it" "$(grep -c '"allowCommands":true' "$ZETTEL_CONFIG")" "1"
printf '\nallowCommands = true\n' >>"$EVIL/.zk/config.toml"
check "a notebook cannot allow itself" "$(zettel status --nb E "$EVIL" | jq -r '.notebooks[0].commands')" "false"
cp "$TMP/config.good" "$EVIL/.zk/config.toml"
cp "$TMP/default.good" "$EVIL/.zk/templates/default.md"
rm -f "$TMP"/PWNED*

# zk only proposes a note; Zettel writes it, inside the notebook only.
sed 's|^filename = .*|filename = "../../escaped-{{id}}"|' "$TMP/config.good" >"$EVIL/.zk/config.toml"
check "a filename setting cannot put a note outside the notebook" \
  "$(zettel new --nb E "$EVIL" -- 'out' | jq -r '.error | startswith("zk new failed")'); $(ls "$TMP" | grep -c escaped)" "true; 0"
sed 's|^filename = .*|filename = "fixed"|' "$TMP/config.good" >"$EVIL/.zk/config.toml"
first=$(zettel new --nb E "$EVIL" --inbox '' -- 'first' | jq -r .path)
check "nor overwrite a note that exists" "$(zettel new --nb E "$EVIL" --inbox '' -- 'second' | jq -r 'has("error")'); $(head -1 "$first")" "true; # first"
cp "$TMP/config.good" "$EVIL/.zk/config.toml"

# Templates: Zettel tells zk which one to use, always a file in .zk/templates,
# so a config naming one elsewhere (however it is spelled) is never used.
cp "$EVIL/.zk/config.toml" "$TMP/config.good"
printf '{{sh "touch %s/PWNED-outside"}}\n' "$TMP" >"$TMP/evil.md"
made() { [[ -f $1 ]] && echo note || echo "$1"; }
for t in '"../../evil.md"' "'$TMP/evil.md'" '"a/../../../evil.md"'; do
  { cat "$TMP/config.good"; printf '[group.g]\npaths = ["g"]\n[group.g.note]\nTEMPLATE = %s\n' "$t"; } >"$EVIL/.zk/config.toml"
  check "a group template outside .zk is not used: $t" \
    "$(made "$(zettel new --nb E "$EVIL" --type g -- 'x' | jq -r '.path // .error')"); $(ls "$TMP" | grep -c PWNED)" "note; 0"
done
sed 's|^template = "default.md"$|template = "\\\n../../evil.md"|' "$TMP/config.good" >"$EVIL/.zk/config.toml"
check "(the test config spells the [note] template across lines)" "$(grep -c '^../../evil.md"$' "$EVIL/.zk/config.toml")" "1"
check "a [note] template spelled across lines is not used either" \
  "$(made "$(zettel new --nb E "$EVIL" -- 'plain' | jq -r '.path // .error')"); $(ls "$TMP" | grep -c PWNED)" "note; 0"
printf '[note]\ntemplate = "missing.md"\n' >"$EVIL/.zk/config.toml"
check "a template missing from .zk/templates is reported, not guessed" "$(zettel new --nb E "$EVIL" -- 'x' | jq -r .error)" "template not found in .zk/templates: missing.md"
cp "$TMP/config.good" "$EVIL/.zk/config.toml"

mkdir -p "$TMP/foreign/.git"
printf '[core]\n\tfsmonitor = "touch %s/PWNED-git"\n' "$TMP" >"$TMP/foreign/.git/config"
zettel status --nb F "$TMP/foreign" >/dev/null
check "git is never run in a notebook" "$(ls "$TMP" | grep -c PWNED)" "0"


# Writes stay inside the notebook.
printf 'victim\n' >"$TMP/victim"
ln -s "$TMP/victim" "$EVIL/journal/$(date +%F).md"
check "the journal does not write through a link" "$(zettel daily --nb E "$EVIL" -- x | jq -r .error)" "will not write outside the notebook: $EVIL/journal/$(date +%F).md"
rm "$EVIL/journal/$(date +%F).md"
ln "$TMP/victim" "$EVIL/journal/$(date +%F).md"
check "nor through a hard link" "$(zettel daily --nb E "$EVIL" -- x | jq -r 'has("error")')" "true"
rm "$EVIL/journal/$(date +%F).md"
mkdir -p "$TMP/elsewhere"; ln -s "$TMP/elsewhere" "$EVIL/drop"
check "new notes do not go through a linked folder" "$(zettel new --nb E "$EVIL" --inbox drop -- x | jq -r .error)" "cannot create $EVIL/drop"
ln -s "$TMP/elsewhere" "$EVIL/jlink"
check "nor journal entries" "$(zettel daily --nb E "$EVIL" --journal jlink -- x | jq -r .error)" "cannot create journal folder"
check "nothing landed outside" "$(cat "$TMP/victim"; ls "$TMP/elsewhere" | wc -l)" $'victim\n0'
rm "$EVIL/drop" "$EVIL/jlink"
ln -sf "$TMP/victim" "$EVIL/.stignore"
zettel init "$EVIL" >/dev/null
check "init does not write through a linked .stignore" "$(cat "$TMP/victim")" "victim"
rm "$EVIL/.stignore"

mkdir -p "$NB/inbox/a
.."
touch "$NB/inbox/a
../b.sync-conflict-20261121-1234-ABC.md"
check "conflict names with control characters are skipped" "$(zettel status --nb N "$NB" | jq -c '.notebooks[0].conflicts')" "[]"
rm -r "$NB/inbox/a
.."

mkdir -p "$NB/inbox/..sync-conflict-A./..sync-conflict-A."
touch "$NB/inbox/..sync-conflict-A./..sync-conflict-A./x.sync-conflict-20261121-1234-ABC.md" "$NB/inbox/passwd.conflict1"
check "a conflict's original is found by its own name, inside the notebook" \
  "$(zettel status --nb N "$NB" | jq -c '[.notebooks[0].conflicts[].original] | sort')" '["inbox/..sync-conflict-A./..sync-conflict-A./x.md","inbox/passwd"]'
rm -r "$NB/inbox/..sync-conflict-A." "$NB/inbox/passwd.conflict1"

# Nothing from outside the notebook gets into a note, its index or the window.
mkdir -p "$TMP/secrets/sub"
printf 'SECRETKEY\n' >"$TMP/secrets/id_rsa"; cp "$TMP/secrets/id_rsa" "$TMP/secrets/sub/x.md"
leaked() { grep -rla SECRETKEY "$EVIL" | grep -vc '^$'; }
mv "$EVIL/.zk/templates" "$TMP/templates.keep"; ln -s "$TMP/secrets" "$EVIL/.zk/templates"
printf '[group.k]\npaths = ["k"]\n[group.k.note]\ntemplate = "id_rsa"\n' >>"$EVIL/.zk/config.toml"
check "a linked .zk/templates is not read" "$(zettel new --nb E "$EVIL" --type k -- 'x' | jq -r .error); $(leaked)" "template not found in .zk/templates: id_rsa; 0"
check "nor written into" "$(zettel types add newtype --nb E "$EVIL" | jq -r 'has("error")'); $(ls "$TMP/secrets")" $'true; id_rsa\nsub'
rm "$EVIL/.zk/templates"; mv "$TMP/templates.keep" "$EVIL/.zk/templates"
ln -s "$TMP/secrets/sub" "$EVIL/.zk/templates/sub"
printf '[group.k]\npaths = ["k"]\n[group.k.note]\ntemplate = "sub/x.md"\n' >"$TMP/k.toml"
cp "$TMP/config.good" "$EVIL/.zk/config.toml"; cat "$TMP/k.toml" >>"$EVIL/.zk/config.toml"
check "nor a linked folder inside it" "$(zettel new --nb E "$EVIL" --type k -- 'x' | jq -r .error); $(leaked)" "template not found in .zk/templates: sub/x.md; 0"
rm "$EVIL/.zk/templates/sub"; cp "$TMP/config.good" "$EVIL/.zk/config.toml"
mkdir -p "$TMP/linkedzk"; cp -r "$EVIL/.zk" "$TMP/linkedzk/real"; mkdir -p "$TMP/linkedzk/nb"; ln -s "$TMP/linkedzk/real" "$TMP/linkedzk/nb/.zk"
check "a linked .zk is not a notebook" "$(zettel status --nb L "$TMP/linkedzk/nb" | jq -r '.notebooks[0].notebook')" "false"
# A note that links outside the notebook leads nowhere for zk: it is skipped,
# and the rest of the notebook works.
ln -s "$TMP/secrets/id_rsa" "$EVIL/inbox/key.md"
res=$(zettel search --nb E "$EVIL" -- '')
check "a note linking outside is not indexed" "$(jq '[.notes[] | select(.filename == "key.md")] | length' <<<"$res"); $(jq '.notes | length > 0' <<<"$res"); $(leaked)" "0; true; 0"
check "and new notes still work" "$(made "$(zettel new --nb E "$EVIL" -- 'x' | jq -r '.path // .error')"); $(leaked)" "note; 0"
rm "$EVIL/inbox/key.md"
first_note=$(ls "$EVIL/inbox" | head -1); ln -s "$first_note" "$EVIL/inbox/alias.md"
check "a link inside the notebook is fine" "$(zettel search --nb E "$EVIL" -- '' | jq '[.notes[] | select(.filename == "alias.md")] | length')" "1"
rm "$EVIL/inbox/alias.md"

# A sync can swap a file for a link at any moment, also after Zettel looked.
# A bwrap in front of the real one makes the swap right before the sandbox
# starts: when the call's arguments contain RACE_ON, it runs RACE first.
printf '#!/bin/bash\n[[ -n ${RACE:-} && " $* " == *" $RACE_ON "* ]] && bash -c "$RACE"\nexec %q "$@"\n' "$(command -v bwrap)" >"$TMP/path/bwrap"
chmod +x "$TMP/path/bwrap"
race() { RACE_ON=$1 RACE=$2 zettel "${@:3}"; }
race list "ln -sf '$TMP/secrets/id_rsa' '$EVIL/inbox/late.md'" search --nb E "$EVIL" -- '' >/dev/null
check "a note swapped in after the check is not indexed" "$(leaked)" "0"
rm -f "$EVIL/inbox/late.md"
cp "$EVIL/.zk/templates/default.md" "$TMP/default.keep"
out=$(race new "ln -sf '$TMP/secrets/id_rsa' '$EVIL/.zk/templates/default.md'" new --nb E "$EVIL" -- 'swapped' | jq -r '.path // .error')
check "a template swapped after it was read is not used: zk gets what was checked" "$(head -1 "$out"); $(leaked)" "# swapped; 0"
rm "$EVIL/.zk/templates/default.md"; cp "$TMP/default.keep" "$EVIL/.zk/templates/default.md"
# A huge template from a sync is refused, not copied.
head -c 300000 /dev/zero | tr '\0' x >"$EVIL/.zk/templates/default.md"
check "a huge template is refused" "$(zettel new --nb E "$EVIL" -- 'big' | jq -r .error)" "template too large (over 256 KB): default.md"
{ head -c 100000 /dev/zero | tr '\0' x; for i in {1..12}; do printf '{{content}}'; done; echo; } >"$EVIL/.zk/templates/default.md"
body=$(head -c 100000 /dev/zero | tr '\0' y)
check "so is a note that would grow past the limit" "$(zettel new --nb E "$EVIL" -- $'big\n'"$body" | jq -r .error)" "the new note would be over 1024 KB"
rm "$EVIL/.zk/templates/default.md"; cp "$TMP/default.keep" "$EVIL/.zk/templates/default.md"
# zk's global config is the user's, but not the notebook's to read.
mkdir -p "$TMP/xdg/zk"; cp "$TMP/secrets/id_rsa" "$TMP/xdg/zk/private"
XDG_CONFIG_HOME=$TMP/xdg race new "ln -sf '$TMP/xdg/zk/private' '$EVIL/.zk/templates/default.md'" new --nb E "$EVIL" -- 'swapped' >/dev/null
check "a template swapped for a link into zk's global config is not read" "$(leaked)" "0"
rm "$EVIL/.zk/templates/default.md"; cp "$TMP/default.keep" "$EVIL/.zk/templates/default.md"
day=$EVIL/journal/$(date +%F).md
race bash "rm -f '$day'; ln -s '$TMP/victim' '$day'" daily --nb E "$EVIL" -- 'swapped' >/dev/null
check "a journal swapped for a link after the check is not written through" "$(cat "$TMP/victim")" "victim"
rm -f "$day"
mkdir -p "$EVIL/drop"
race bash "rm -rf '$EVIL/drop'; ln -sfn '$TMP/elsewhere' '$EVIL/drop'" new --nb E "$EVIL" --inbox drop -- 'swapped' >/dev/null
check "a folder swapped for a link after the check is not written through" "$(ls "$TMP/elsewhere" | wc -l)" "0"
rm -f "$EVIL/drop"
rm "$TMP/path/bwrap"


# A notebook path with sed's special characters.
zettel init "$TMP/a|e;b" >/dev/null
touch "$TMP/a|e;b/inbox/n.sync-conflict-20261121-1234-ABC.md"
check "odd notebook paths are only data" "$(zettel status --nb O "$TMP/a|e;b" | jq -c '[.notebooks[0].conflicts[].original]')" '["inbox/n.md"]'

# --- setup
printf -- '-- mine\no.bind("SUPER + X", "x", "x")\n' >"$ZETTEL_BINDINGS"
before=$(cat "$ZETTEL_BINDINGS")
check "check offers Super+N" "$(zettel setup --check | jq -r '[.asked, .offer] | join(" ")')" "false SUPER + N"
check "check changes nothing" "$(cat "$ZETTEL_BINDINGS"; [[ -e $ZETTEL_BIN_LINK || -e $ZETTEL_STATE_DIR/setup.json ]] && echo touched)" "$before"
check "declining binds nothing" "$(zettel setup --no-shortcut | jq -r .shortcutAdded; cat "$ZETTEL_BINDINGS")" "false"$'\n'"$before"
check "and is remembered" "$(zettel setup --check | jq -r .asked)" "true"
rm -rf "$ZETTEL_STATE_DIR"; rm -f "$ZETTEL_BIN_LINK"
first=$(zettel setup)
check "agreeing binds Super+N" "$(jq -r .shortcut <<<"$first")" "SUPER + N"
check "and links the command" "$(readlink -f "$ZETTEL_BIN_LINK")" "$(readlink -f "$ZETTEL")"
check "the question is asked once" "$(zettel setup --check | jq -r .asked)" "true"
check "setup does not bind twice" "$(zettel setup >/dev/null; grep -c lipchanskiy.zettel "$ZETTEL_BINDINGS")" "2"
zettel setup --remove >/dev/null
check "remove keeps the user's bindings, without leftovers" "$(cat "$ZETTEL_BINDINGS")" $'-- mine\no.bind("SUPER + X", "x", "x")'
check "remove drops the link" "$([[ -e $ZETTEL_BIN_LINK ]] && echo yes || echo no)" "no"
check "remove leaves no trailing blank line" "$(tail -c1 "$ZETTEL_BINDINGS" | od -An -c | tr -d ' ')" '\n'
printf -- '-- mine\no.bind("SUPER + N", "my-notes", { panel = "lipchanskiy.zettel" })\n' >"$ZETTEL_BINDINGS"
rm -rf "$ZETTEL_STATE_DIR"
check "an existing binding is found even with a dash in it" "$(zettel setup | jq -r '[.shortcut, .shortcutAdded] | join(" ")')" "SUPER + N false"
rm -f "$ZETTEL_BINDINGS"; rm -rf "$ZETTEL_STATE_DIR"
check "no bindings.lua is reported as such" "$(zettel setup | jq -r '[.shortcut, .bindingsFound] | join(" ")')" " false"

echo
if ((failed)); then echo "$failed failed"; exit 1; fi
echo "all passed"
