"""Enforce useful, actual XCTest evidence; a green test alone isn't image delivery."""
from pathlib import Path
import sys


def required(family):
    full = ["Composer-startup", "Composer-picker-first", "Composer-picker-second", "01-terminal", "02-authentication-rejected", "03-connected-chat", "05-waiting-for-model",
            "06-model-reply", "07-bridge-approval", "08-bridge-result", "09-native-openui-table", "10-rejected-replacement", "11-keyboard-and-header", "12-held-native-openui-preview", "15-provider-model-picker"]
    full += ["History-filtered-reply", "History-pinned-order", "History-edit-draft",
             "History-restored-original", "Composer-favorite-precedes-recent",
             "Composer-recent-other-first", "Composer-recent-model-first", "Bridge-activity-four-outcomes"]
    if family == "iPad":
        full += ["04-landscape-sidebar", "14-sidebar-collapsed"]
    elif family != "iPhone":
        raise ValueError("Unexpected simulator family")
    for mode in ("full", "reduced"):
        full += [mode + "-" + phase for phase in ("thinking", "partial-reply", "completed-reply", "cancelled")]
    frames = [f"{mode}-{phase}-orb-frame-{index}" for mode in ("full", "reduced")
              for phase in ("idle", "thinking", "streaming", "completed") for index in range(3)]
    backdrop = [f"Native-backdrop-{mode}-{index}"
                for mode, count in (("full", 4), ("reduced", 3)) for index in range(count)]
    touch = [f"Native-backdrop-touch-{mode}-{moment}"
             for mode in ("full", "reduced") for moment in ("before", "contact")]
    touch.append("Native-backdrop-touch-full-released")
    portrait = [f"Native-backdrop-portrait-{mode}-{phase}"
                for mode in ("full", "reduced") for phase in ("before", "contact", "released")] if family == "iPad" else []
    return ["Native-" + name for name in full] + frames + backdrop + touch + portrait


def verify(folder, family):
    images = [f for f in folder.iterdir() if f.is_file() and f.suffix.lower() in {".jpg", ".jpeg", ".png"}
              and f.stat().st_size > 40]
    missing = [prefix for prefix in required(family) if not any(f.stem.startswith(prefix) for f in images)]
    if missing:
        raise ValueError("Missing named native screenshots: " + ", ".join(missing))
    print(f"{family}: all {len(required(family))} screenshot/frame captures exported")


if __name__ == "__main__":
    verify(Path(sys.argv[1]), sys.argv[2])
