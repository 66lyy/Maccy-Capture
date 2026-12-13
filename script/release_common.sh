release_checksums() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$@"
  else
    shasum -a 256 "$@"
  fi
}

check_release_files() {
  local zip="$1" dmg="$2" version="$3" build file
  for file in "$zip" "$dmg" BUILD-INFO.txt UPDATE-METADATA.json SHA256SUMS.txt; do
    if [[ ! -f "$file" || ! -s "$file" || -L "$file" ]]; then
      echo "Missing or invalid release file: $file" >&2
      exit 2
    fi
  done
  if [[ -L capture-appcast.xml || ( -e capture-appcast.xml && ! -f capture-appcast.xml ) ]]; then
    echo "Expected a regular appcast file." >&2
    exit 2
  fi
  build="$(jq -er '.version' UPDATE-METADATA.json)" || return
  if [[ ! "$build" =~ ^[0-9]+(\.[0-9]+){0,2}$ ||
    "$zip" != "Maccy-Capture-$version-build$build-${SHA:0:12}-universal.zip" ||
    "$dmg" != "${zip%.zip}.dmg" ]] ||
    ! grep -Fxq "Source revision: $SHA" BUILD-INFO.txt ||
    ! grep -Fxq "Version: $version" BUILD-INFO.txt ||
    ! grep -Fxq "Build version: $build" BUILD-INFO.txt ||
    ! jq -e --arg revision "$SHA" --arg version "$version" --arg zip "$zip" \
      '.sourceRevision == $revision and .shortVersion == $version and .filename == $zip' UPDATE-METADATA.json >/dev/null; then
    echo "Release files do not match the expected version, build and source revision." >&2
    exit 2
  fi
  python3 "$SCRIPT_DIR/generate_update_feed.py" verify --archive "$zip" --print-checksums
}

require_draft() {
  if ! jq -e '.draft == true' <<< "$RELEASE" >/dev/null; then
    echo "A published release for $RELEASE_TAG is immutable; refusing to replace it." >&2
    exit 2
  fi
  if ! jq -e --arg tag "$RELEASE_TAG" --arg sha "$SHA" --arg url "$RELEASE_API" --argjson id "${RELEASE_API##*/}" \
    '.tag_name == $tag and .url == $url and .id == $id and ($sha == "" or .target_commitish == $sha)' \
    <<< "$RELEASE" >/dev/null; then
    echo "The existing draft does not match $RELEASE_TAG at $SHA." >&2
    exit 2
  fi
}

select_draft() {
  local prefix="https://api.github.com/repos/$GH_REPO/releases/"
  RELEASE="$1"
  RELEASE_API="$(jq -er '.url' <<< "$RELEASE")"
  if [[ "$RELEASE_API" != "$prefix"* || ! "${RELEASE_API#"$prefix"}" =~ ^[1-9][0-9]*$ ]]; then
    echo "Invalid API URL for release $RELEASE_TAG." >&2
    exit 2
  fi
  require_draft
}

create_draft() {
  local title="$1" notes="$2" prerelease="$3" response
  response="$(gh api "repos/$GH_REPO/releases" --method POST -f tag_name="$RELEASE_TAG" \
    -f target_commitish="$SHA" -f name="$title" -F body=@"$notes" \
    -F draft=true -F prerelease="$prerelease" -f make_latest=false)"
  select_draft "$response"
}

refresh_draft() {
  local attempt
  if [[ -z "$RELEASE_API" ]]; then
    echo "Could not locate draft release $RELEASE_TAG." >&2
    exit 2
  fi
  for attempt in 1 2 3; do
    if RELEASE="$(gh api "$RELEASE_API" 2>&1)"; then
      require_draft
      return
    fi
    if [[ "$RELEASE" != *"HTTP 404"* || "$attempt" == 3 ]]; then
      echo "Could not refresh draft release $RELEASE_TAG." >&2
      exit 2
    fi
    sleep "$attempt"
  done
}

find_release() {
  local response
  RELEASE_API=""
  RELEASE=""
  if ! response="$(gh api "repos/$GH_REPO/releases/tags/$RELEASE_TAG" 2>&1)"; then
    if [[ "$response" != *"HTTP 404"* ]]; then
      echo "Could not inspect release $RELEASE_TAG." >&2
      exit 2
    fi
    response="$(gh api "repos/$GH_REPO/releases?per_page=100" --paginate | jq -cs --arg tag "$RELEASE_TAG" '
      if length == 0 then error("Missing release list") else . end |
      [.[][] | select(.tag_name == $tag)] |
      if length > 1 then error("Multiple matching releases") else .[0] // empty end')"
    if [[ -z "$response" ]]; then return 0; fi
  fi
  select_draft "$response"
}

upload_immutable_asset() {
  local file="$1" state digest expected asset_id
  refresh_draft
  state="$(jq -r --arg name "$file" '.assets[] | select(.name == $name) | .state' <<< "$RELEASE")"
  case "$state" in
    "") ;;
    starter)
      asset_id="$(jq -r --arg name "$file" '.assets[] | select(.name == $name) | .id' <<< "$RELEASE")"
      if [[ ! "$asset_id" =~ ^[1-9][0-9]*$ ]]; then
        echo "Invalid incomplete upload ID for $file." >&2
        exit 2
      fi
      gh api "repos/$GH_REPO/releases/assets/$asset_id" --method DELETE --silent
      ;;
    uploaded)
      digest="$(jq -r --arg name "$file" '.assets[] | select(.name == $name) | .digest' <<< "$RELEASE")"
      expected="$(release_checksums "$file")"
      if [[ "$digest" == "sha256:${expected%% *}" ]]; then return 0; fi
      echo "Draft asset does not match $file; refusing to replace it." >&2
      exit 2
      ;;
    *)
      echo "Unexpected upload state for $file." >&2
      exit 2
      ;;
  esac
  gh api "https://uploads.github.com/repos/$GH_REPO/releases/${RELEASE_API##*/}/assets?name=$file" \
    --method POST --input "$file" -H 'Content-Type: application/octet-stream' --silent
}

upload_release_assets() {
  local zip="$1" dmg="$2" manifest="$3" asset_id checksum name manifest_file manifest_digest
  upload_immutable_asset "$zip"
  upload_immutable_asset "$dmg"
  upload_immutable_asset BUILD-INFO.txt
  upload_immutable_asset UPDATE-METADATA.json
  refresh_draft
  asset_id="$(jq -r --arg name "$zip" '.assets[] | select(.name == $name and .state == "uploaded") | .id' <<< "$RELEASE")"
  if [[ ! "$asset_id" =~ ^[1-9][0-9]*$ ]]; then
    echo "Could not resolve the uploaded update archive." >&2
    exit 2
  fi
  python3 "$SCRIPT_DIR/generate_update_feed.py" appcast \
    --metadata UPDATE-METADATA.json --repository "$GH_REPO" \
    --asset-id "$asset_id" --archive "$zip" --output capture-appcast.xml
  manifest="$(LC_ALL=C awk '$2 != "capture-appcast.xml"' <<< "$manifest")"
  manifest+=$'\n'"$(release_checksums capture-appcast.xml)"
  release_checksums --check - <<< "$manifest"
  manifest_file="$(mktemp ./SHA256SUMS.XXXXXX)"
  printf '%s\n' "$manifest" > "$manifest_file"
  manifest_digest="$(printf '%s\n' "$manifest" | release_checksums)"
  mv "$manifest_file" SHA256SUMS.txt
  manifest+=$'\n'"${manifest_digest%% *}  SHA256SUMS.txt"
  upload_immutable_asset capture-appcast.xml
  upload_immutable_asset SHA256SUMS.txt
  refresh_draft
  if ! jq -e --arg zip "$zip" --arg dmg "$dmg" '
    ([.assets[] | select(.state == "uploaded") | .name] | sort) ==
    ([$zip, $dmg, "BUILD-INFO.txt", "UPDATE-METADATA.json", "capture-appcast.xml", "SHA256SUMS.txt"] | sort)
    and (.assets | length == 6)' <<< "$RELEASE" >/dev/null; then
    echo "Draft assets are incomplete or unexpected; not publishing." >&2
    exit 2
  fi
  while read -r checksum name; do
    if ! jq -e --arg file "$name" --arg digest "sha256:$checksum" \
      'any(.assets[]; .name == $file and .digest == $digest)' <<< "$RELEASE" >/dev/null; then
      echo "Draft checksum mismatch for $name; not publishing." >&2
      exit 2
    fi
  done <<< "$manifest"
}
