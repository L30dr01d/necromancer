# Necromancer 💀

*Raise your daemons. Keep them alive.*

Manage macOS LaunchDaemons from Zsh. 
It needs *no* package manager or Python.

## Setup

Download [necromancer.zsh](necromancer.zsh) into `~/.config/necromancer/`.

```zsh
curl -fsSL --create-dirs \
  -o "$HOME/.config/necromancer/necromancer.zsh" \
  "https://raw.githubusercontent.com/L30dr01d/necromancer/refs/heads/master/necromancer.zsh"
```

Add this line to `~/.zshrc` and open a new terminal.

```zsh
source "$HOME/.config/necromancer/necromancer.zsh"
```

## Register a service

Change to the directory where the program should run. Use your regular
account. Necromancer calls `sudo` for operations that require administrator access.

```zsh
cd "$HOME/myapp"
necro add myapp /usr/local/bin/myapp --port 4000
necro list
```

- The root-owned plist is readable by everyone (0644). 
  Keep passwords and tokens out of command arguments.
  Manage log retention separately.
- The program runs as the user who added it. 
  It gets the saved working directory and launchd's environment.
  It does not source your shell profile.
  Ensure files are accessible at boot and avoid dependencies on a GUI session.

**Adding a service only installs its plist.**
It starts at the next boot, even before login. 
To start it now and follow its output, run

```zsh
necro start myapp
necro status myapp
```

## Commands

| Command | Effect |
| --- | --- |
| `necro add NAME EXECUTABLE [ARG ...]` | Install a new job. Existing names are never overwritten. |
| `necro list` | Print full paths matching `/Library/LaunchDaemons/local.*.plist`, including other local jobs, one per line. |
| `necro start NAME` | Load and start an installed job. |
| `necro status NAME` | Show launchctl details. An unloaded job returns an error. |
| `necro restart NAME` | Force a loaded job to restart. |
| `necro stop NAME` | Unload until the next boot or explicit start. |
| `necro logs NAME` | Follow combined stdout and stderr. The log may be absent before first start. Press Ctrl-C to leave the log viewer. The service keeps running. |
| `necro remove NAME` | Unload if necessary and delete the plist. Keep the log. |
| `necro help` | Show usage. |

Names accept ASCII letters, digits, underscores and hyphens.
Use the exact spelling for named commands.
Each name is shared across the Mac. 
For `myapp`, the system label is `local.necro.myapp`. 
Its files are

- `/Library/LaunchDaemons/local.necro.myapp.plist`
- `~/Library/Logs/local.necro.myapp.log` in the registering user's home directory

The service creates its log on first launch. Older plists still point to
`/var/log`, where a regular user may be unable to create the file. To switch
an existing job to the new location, remove it and add it again from its
original working directory with the same command and arguments.

## License

Necromancer is licensed under the [Apache License, Version 2.0](LICENSE).
