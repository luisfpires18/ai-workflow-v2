"""SessionStart hook: install the plugins the project's .claude/settings.json enables and this PC lacks,
and update the ones it has.

A marketplace this PC does not know is added from extraKnownMarketplaces in the same file.
Never blocks the session: any failure is printed or ignored, and the exit code is always 0.
"""
import json
import os
import shutil
import subprocess

ROOT = os.environ.get("CLAUDE_PROJECT_DIR") or os.getcwd()
CLAUDE = shutil.which("claude")


def claude(*args):
    return subprocess.run([CLAUDE, "plugin", *args], cwd=ROOT, stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, encoding="utf-8", errors="replace")


def main():
    with open(os.path.join(ROOT, ".claude", "settings.json"), encoding="utf-8") as fh:
        settings = json.load(fh)
    wanted = [plugin for plugin, on in (settings.get("enabledPlugins") or {}).items() if on]
    if not wanted or not CLAUDE:
        return
    have = {plugin["id"] for plugin in json.loads(claude("list", "--json").stdout)}
    for plugin in sorted(set(wanted) & have):
        claude("update", plugin, "--scope", "project")  # a project's copy never updates by itself
    missing = [plugin for plugin in wanted if plugin not in have]
    if not missing:
        return
    known = {market["name"] for market in json.loads(claude("marketplace", "list", "--json").stdout)}
    declared = settings.get("extraKnownMarketplaces") or {}
    for plugin in missing:
        market = plugin.partition("@")[2]
        source = (declared.get(market) or {}).get("source") or {}
        where = source.get("repo") or source.get("url") or source.get("path")
        if market not in known and where:
            claude("marketplace", "add", where)
            known.add(market)
        # No --yes: a plugin that installs by running a command stays a human decision.
        done = claude("install", plugin, "--scope", "project")
        if done.returncode == 0:
            print(f"{plugin}: installed, run /reload-plugins")
        else:
            print(f"{plugin}: install failed: {(done.stderr or done.stdout).strip()[-300:]}")


try:
    main()
except (OSError, ValueError, KeyError, TypeError, AttributeError):
    pass  # no settings file, or output this hook cannot read
