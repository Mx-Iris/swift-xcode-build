#!/bin/zsh -f
# Double-click to build swift-xcode-build in release mode and link it into ~/.local/bin.
# Safe to run again: it rebuilds and replaces the link.
#
# Over ssh, on a machine nobody sits at, pass --non-interactive so the script does not wait for a key:
#   ssh <host> 'zsh -f "<repository>/Install swift-xcode-build.command" --non-interactive'

repositoryRoot=${0:A:h}
binDirectory=$HOME/.local/bin
isInteractive=1
[[ ${1-} == --non-interactive ]] && isInteractive=0

finish() {
  if (( isInteractive )); then
    print
    read -rsk 1 "?Press any key to close this window."
  fi
  exit $1
}

print "Building swift-xcode-build in $repositoryRoot ..."
buildCommand=(/usr/bin/swift build -c release --product swift-xcode-build --package-path "$repositoryRoot")
# On machines that queue agent builds, wait in the same queue instead of competing for every core.
if [[ -x $binDirectory/queued-build ]]; then
  buildCommand=("$binDirectory/queued-build" "${buildCommand[@]}")
fi
if ! "${buildCommand[@]}"; then
  print -u2 "The build failed; nothing was installed."
  finish 1
fi

builtExecutable=$repositoryRoot/.build/release/swift-xcode-build
mkdir -p "$binDirectory"
ln -sf "$builtExecutable" "$binDirectory/swift-xcode-build"
print "Linked $binDirectory/swift-xcode-build -> $builtExecutable"

if [[ ":$PATH:" != *":$binDirectory:"* ]]; then
  print "Note: $binDirectory is not on your PATH; add it to use swift-xcode-build from any directory."
fi
"$binDirectory/swift-xcode-build" --version >/dev/null && print "swift-xcode-build $("$binDirectory/swift-xcode-build" --version) is ready."
finish 0
