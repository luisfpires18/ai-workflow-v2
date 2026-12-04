"""Remove the old ai-workflow (v1) layer from ~/.claude on this machine.

Dry run by default: prints what it would do and changes nothing.
    python scripts/reset_v1.py            # show the plan
    python scripts/reset_v1.py --apply    # do it
    python scripts/reset_v1.py --drop-rtk --apply   # after installing the plugin: also drop the
                                                    # settings.json copy of "rtk hook claude" (the plugin has one)

Nothing is deleted. Removed files are moved to ~/.claude-reset-backup-<date>, next to copies of
the original settings.json and CLAUDE.md. Plugins, MCP servers, skills and permissions are not touched.
"""
import datetime
import json
import os
import shutil
import sys

APPLY = "--apply" in sys.argv
DROP_RTK = "--drop-rtk" in sys.argv
C = os.path.expanduser(os.path.join("~", ".claude"))
BAK = os.path.expanduser(os.path.join("~", ".claude-reset-backup-" + datetime.datetime.now().strftime("%Y-%m-%d-%H%M%S")))
OLD_FILES = ["agents/wf-asset.md", "agents/wf-coder.md", "agents/wf-planner.md", "agents/wf-reviewer.md",
             "agents/wf-tester.md", "ai-workflow-machine.json", "ai-workflow-backups",
             "settings.json.bak", "settings.json.pre-jarvis"]


def is_old(line):
    """A CLAUDE.md line that belongs to v1: its WORKFLOW.md pointer or its aiw markers."""
    return "WORKFLOW.md" in line or line.lstrip().startswith("<!-- aiw:")


def main():
    settings_path = os.path.join(C, "settings.json")
    claude_md = os.path.join(C, "CLAUDE.md")
    if not os.path.exists(settings_path):
        print("No", settings_path, "on this machine: no user-level hooks to clean.")
        return
    with open(settings_path, encoding="utf-8") as fh:
        settings = json.load(fh)

    # Hooks that run a script from the old repo go; every other hook stays.
    removed, kept = [], []
    hooks = settings.get("hooks", {})
    for event in list(hooks):
        groups = []
        for group in hooks[event]:
            keep = []
            for hook in group.get("hooks", []):
                cmd = hook.get("command", "")
                label = f"{event} [{group.get('matcher', '')}] {cmd[-70:]}"
                if "ai-workflow" in cmd.replace("\\", "/") or (DROP_RTK and cmd.strip() == "rtk hook claude"):
                    removed.append(label)
                else:
                    keep.append(hook)
                    kept.append(label)
            if keep:
                groups.append({**group, "hooks": keep})
        if groups:
            hooks[event] = groups
        else:
            del hooks[event]

    lines = []
    if os.path.exists(claude_md):
        with open(claude_md, encoding="utf-8") as fh:
            lines = fh.readlines()
    dropped = [line.strip() for line in lines if is_old(line)]
    present = [name for name in OLD_FILES if os.path.exists(os.path.join(C, *name.split("/")))]

    print("machine:", os.environ.get("COMPUTERNAME", "?"), "| mode:", "APPLY" if APPLY else "dry run")
    print("hooks to remove:", len(removed))
    for item in removed:
        print("  -", item)
    print("hooks kept:", len(kept))
    for item in kept:
        print("  +", item)
    print("CLAUDE.md lines to drop:", len(dropped))
    for item in dropped:
        print("  -", item[:100])
    print("files to move to the backup:", ", ".join(present) or "none")
    if not APPLY:
        print("\nNothing changed. Run again with --apply to do it.")
        return

    os.makedirs(BAK, exist_ok=False)
    shutil.copy2(settings_path, os.path.join(BAK, "settings.json"))
    if lines:
        shutil.copy2(claude_md, os.path.join(BAK, "CLAUDE.md"))
    with open(settings_path, "w", encoding="utf-8", newline="\n") as fh:
        json.dump(settings, fh, indent=2, ensure_ascii=False)
        fh.write("\n")
    if dropped:
        with open(claude_md, "w", encoding="utf-8", newline="") as fh:
            fh.writelines(line for line in lines if not is_old(line))
    for name in present:
        dst = os.path.join(BAK, *name.split("/"))
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        shutil.move(os.path.join(C, *name.split("/")), dst)
    print("\nDone. Backup:", BAK)


main()
