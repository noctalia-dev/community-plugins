#!/bin/sh
set -eu

if [ "$#" -ne 2 ]; then
    echo "Usage: sh android/build.sh /path/to/android.jar /path/to/d8" >&2
    exit 2
fi

plugin_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
build_dir=$(mktemp -d)
trap 'rm -rf -- "$build_dir"' EXIT

javac --release 8 -classpath "$1" -d "$build_dir" "$plugin_dir/android/AppIconReader.java"
"$2" --release --min-api 29 --lib "$1" --output "$build_dir" \
    "$build_dir/org/androidconnect/icons/AppIconReader.class"

touch -t 200001010000 "$build_dir/classes.dex"
zip -q -X -j "$build_dir/app-icons.jar" "$build_dir/classes.dex"
cp "$build_dir/app-icons.jar" "$plugin_dir/Assets/app-icons.jar"
