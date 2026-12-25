#!/bin/bash
# Scratch only. Makes two throwaway checkouts (old = main, new = the branch), adds the probe, and runs it.
set -uo pipefail
B=/private/tmp/trouve-probe; R="$HOME/Repos/trouve"
case "$1" in
setup)
  mkdir -p "$B"; cd "$R" && git fetch -q origin main claude/project-thread-wq36ax
  git worktree add -q --detach "$B/old" origin/main; git worktree add -q --detach "$B/new" origin/claude/project-thread-wq36ax
  for v in old new; do cd "$B/$v"; S=Sources/Trouve
    cp "$B/new/scratch-probe/Probe.swift" $S/
    # Its own support folder, and never the keychain, notifications or Finder.
    perl -0pi -e 's/FileManager\.default\s*\.urls\(for: \.applicationSupportDirectory, in: \.userDomainMask\)\[0\]/URL(fileURLWithPath: ProcessInfo.processInfo.environment["PROBE_BASE"]! + "\/support")/g' $(grep -rl applicationSupportDirectory Sources)
    perl -pi -e 's/var apiKey = BookOrbitKeychain\.read\(\)/var apiKey = ""/' $S/BookOrbit.swift
    perl -pi -e 's/^(\s*)UNUserNotificationCenter\.current\(\)\.delegate = self.*/$1Probe.run()/' $S/TrouveApp.swift
    perl -0pi -e 's/(nonisolated static func send\(_ comment: String, to url: URL\) -> String\? \{\n)/$1        if true { return nil }\n/' $S/FinderComment.swift
    perl -0pi -e 's/(        \.padding\(20\)\n)(        \/\/ Icons, order)/$1        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("probe-select"))) { selection = \$0.object as? String }\n        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("probe-remove"))) { _ in shelves.removeAll { \$0.id == selection }; selection = nil }\n$2/' $S/ReadingSettings.swift
    echo "$v: support left: $(grep -rn 'applicationSupportDirectory' Sources | wc -l), keychain read: $(grep -c 'BookOrbitKeychain.read()' $S/BookOrbit.swift), probe hooks: $(grep -c 'Probe.run' $S/TrouveApp.swift) $(grep -c 'probe-' $S/ReadingSettings.swift) $(grep -c 'if true { return nil }' $S/FinderComment.swift)"
  done;;
build) cd "$B/$2" && swift build --product Trouve 2>&1 | grep -E "error|warning: |Compiling|Build" | tail -15;;
run) # run old|new shelf|keys|preview|index [active]
  D="$B/run-$2-$3"; rm -rf "$D"; mkdir -p "$D/files" "$D/support" "$D/home"
  for i in $(seq 0 39); do echo "file $i apple" > "$D/files/f$i.txt"; done
  seq 1 300 | sed 's/^/Line /; s/$/ ORIGINAL apple/' > "$D/files/a.txt"
  PROBE=$3 PROBE_BASE="$D" PROBE_ACTIVE="${4:-0}" CFFIXED_USER_HOME="$D/home" "$B/$2/.build/debug/Trouve" > "$D/out.txt" 2>&1 &
  P=$!; for _ in $(seq 1 170); do kill -0 $P 2>/dev/null || break; sleep 1; done
  if kill -0 $P 2>/dev/null; then echo "still running after 170 s: stopping it"; kill $P; fi
  wait $P; echo "exit status $?"; grep -E "PROBE|Fatal|rror:" "$D/out.txt" | cut -c1-400;;
clean) cd "$R"; for v in old new; do git worktree remove --force "$B/$v"; done; git worktree list; rm -rf "$B";;
esac
