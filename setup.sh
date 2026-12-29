#!/usr/bin/env bash
# Sets up Zen the same way on macOS (run from hypr-mac) and Linux (run from dotfiles).
# Safe to re-run. Quit Zen first for the mods list and the Library -> Downloads button swap.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$(uname)" = Darwin ]; then
	command -v brew >/dev/null && brew install --cask zen 2>/dev/null || true
	PROFILES="$HOME/Library/Application Support/zen"
	ROOTS=("$PROFILES")
	running() { pgrep -f "Zen.app/Contents/MacOS/zen" >/dev/null; }
else
	command -v zen-browser >/dev/null || yay -S --needed --noconfirm zen-browser-bin
	command -v jq >/dev/null && command -v sqlite3 >/dev/null || sudo pacman -S --needed --noconfirm jq sqlite
	PROFILES="$HOME/.config/zen"
	[ -f "$PROFILES/profiles.ini" ] || PROFILES="$HOME/.zen"
	# Zen has used both (1.24.2 went back to ~/.zen with a new profile), so set up every profile in either
	ROOTS=("$HOME/.config/zen" "$HOME/.zen")
	running() { pgrep -x zen-bin >/dev/null; }
fi

echo "==> zen: policies (policies.json + extensions.txt)"
ext=$(grep -v -e '^#' -e '^$' "$REPO/extensions.txt" | jq -R -n '[inputs | split(" ") | {key: .[0], value: {
	install_url: "https://addons.mozilla.org/firefox/downloads/latest/\(.[1])/latest.xpi",
	installation_mode: "normal_installed"}}] | from_entries')
policies=$(jq --argjson ext "$ext" '.ExtensionSettings = $ext' "$REPO/policies.json")
if [ "$(uname)" = Darwin ]; then
	# policy prefs (domain = bundle id), one key per policy, so the signed app bundle is never touched
	defaults write app.zen-browser.zen EnterprisePoliciesEnabled -bool true
	for key in $(jq -r 'keys[]' <<<"$policies"); do
		defaults write app.zen-browser.zen "$key" "$(jq --arg k "$key" '.[$k]' <<<"$policies" |
			plutil -convert xml1 -o - - | sed -n '/^<dict>/,/^<\/dict>/p')"
	done
else
	# in /etc, not the package's distribution/policies.json, which every Zen update overwrites (search engines gone, back
	# to Google). Zen reads only the /etc one when it exists, so the package's own policies are merged in
	file=/etc/zen/policies/policies.json
	tmp=$(mktemp)
	jq --argjson p "$policies" '.policies += $p' /opt/zen-browser-bin/distribution/policies.json >"$tmp"
	sudo install -Dm644 "$tmp" "$file"
	rm "$tmp"
fi

echo "==> zen: profiles"
if [ ! -f "$PROFILES/profiles.ini" ]; then
	# fresh install: start Zen once without a window so it makes its own default profiles (the same ones a first
	# launch would, so it opens them later and Firefox Sync can be signed into as usual), then stop it
	echo "  no profile yet, creating it"
	if [ "$(uname)" = Darwin ]; then zen=/Applications/Zen.app/Contents/MacOS/zen; else zen=zen-browser; fi
	MOZ_NO_REMOTE=1 "$zen" --headless --no-remote >/dev/null 2>&1 &
	pid=$!
	for _ in $(seq 60); do [ -f "$PROFILES/installs.ini" ] && break; sleep 0.5; done
	sleep 2
	kill $pid 2>/dev/null || true
	wait $pid 2>/dev/null || true
	if [ ! -f "$PROFILES/profiles.ini" ]; then
		echo "  Zen didn't create a profile - open it once, quit it and re-run this"
		exit 0
	fi
fi
running && echo "  Zen is running: skipping the mods list, Little Zen off for external links, Library button, Vimium and Dark Reader settings (quit Zen and re-run for those)"
for root in "${ROOTS[@]}"; do
[ -f "$root/profiles.ini" ] || continue
sed -n 's/^Path=//p' "$root/profiles.ini" | while read -r p; do
	dir="$root/$p"
	[ -d "$dir" ] || continue
	if [ -e "$dir/chrome" ] && [ ! -L "$dir/chrome" ]; then rm -rf "$dir/chrome.bak" && mv "$dir/chrome" "$dir/chrome.bak"; fi
	ln -sfn "$REPO/chrome" "$dir/chrome"
	ln -sf "$REPO/user.js" "$dir/user.js"
	# merged, not linked: Zen rewrites customKeys.json when shortcuts are changed in settings
	keys="$dir/customKeys.json"
	[ -f "$keys" ] || echo '{}' >"$keys"
	jq -s '.[0] * .[1]' "$keys" "$REPO/customKeys.json" >"$keys.tmp" && mv "$keys.tmp" "$keys"
	if ! running; then
		cp "$REPO/zen-themes.json" "$dir/zen-themes.json"
		# links from other apps open in the last-used space, not a "Little Zen" window (Zen 1.25's default). Space
		# Routing keeps this in a mozlz4 file, not a pref: magic, size 56, then one literal-only LZ4 block of the JSON
		# ponytail: only written when missing, so routes made in settings survive; toggle Settings > Links if one exists
		routes="$dir/zen-space-routing.jsonlz4"
		[ -f "$routes" ] || printf '\x6d\x6f\x7a\x4c\x7a\x34\x30\x00\x38\x00\x00\x00\xf0\x29%s' \
			'{"routes":[],"defaultRouteExternal":"most-recent-space"}' >"$routes"
		# Library button -> Downloads button (zen.library.enabled=false only changes the default for new profiles)
		if [ -f "$dir/prefs.js" ]; then
			sed -i.bak 's/\\"zen-library-button\\"/\\"downloads-button\\"/' "$dir/prefs.js" && rm "$dir/prefs.js.bak"
		fi
		# Vimium and Dark Reader settings live in each extension's storage.sync: merge <name>.json over them (keys it
		# doesn't name stay) and bump the change counter so Firefox Sync uploads them. The table appears once any add-on has used it
		if [ -f "$dir/storage-sync-v2.sqlite" ]; then
			for ext in "{d7742d87-e61d-4b78-b8a1-b469842139fa} vimium" "addon@darkreader.org darkreader"; do
				set -- $ext
				sqlite3 "$dir/storage-sync-v2.sqlite" "INSERT INTO storage_sync_data (ext_id, data)
					VALUES ('$1', json(readfile('$REPO/$2.json')))
					ON CONFLICT (ext_id) DO UPDATE SET data = json_patch(coalesce(data, '{}'), excluded.data),
					sync_change_counter = sync_change_counter + 1"
			done
		fi
	fi
done
done
echo "==> zen: done, restart Zen to apply"
