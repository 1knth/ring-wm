build:
    swift build

# Everything that runs without touching the desktop.
test:
    swift test --skip RingPrivateTests --skip RingAXTests --skip RingInputLiveTests


# The tests that need the desktop: they open small windows of their own, one makes and removes a Space, and
# two create listen-only event taps. Needs Accessibility for the terminal, an unlocked screen, and no other
# tiling window manager running.
test-live:
    swift test --filter RingPrivateTests
    swift test --filter RingAXTests
    swift test --filter RingInputLiveTests

# A long run of random tree operations: just soak 200
soak seeds="200":
    RING_SOAK={{seeds}} swift test --filter everyOperationKeepsTheTreeSound

bundle *flags:
    scripts/bundle.sh {{flags}}

# Debug bundle, replace any running ring, and run attached so the log streams here.
run: kill
    scripts/bundle.sh --debug
    ./build/ring.app/Contents/MacOS/ring

kill:
    pkill -f "ring.app/Contents/MacOS/ring" || true

# Symlink the bundled CLI into ~/.local/bin so `ring <command>` works from any shell.
install: bundle
    mkdir -p ~/.local/bin
    ln -sf "$PWD/build/ring.app/Contents/MacOS/ring" ~/.local/bin/ring
    ln -sf "$PWD/build/ring.app/Contents/MacOS/ring-msg" ~/.local/bin/ring-msg
    ls -l ~/.local/bin/ring ~/.local/bin/ring-msg


# Build, sign with Developer ID, notarize, staple and zip into dist/.
package version:
    scripts/package-release.sh {{quote(version)}}

# Build a universal dist/Ring-X.Y.dmg with the local signing identity, without notarizing.
dmg version:
    scripts/package-dmg.sh {{quote(version)}}
