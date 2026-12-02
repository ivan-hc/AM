## Run AppImages using custom environment variables
Starting with version 11, "AM" allows you to set custom variables for launching your AppImages.

This is made possible via the `--env` option (or simply `env`). By running the command:

```
am --env {APPNAME}
```

the AppImage is renamed with a `.real` extension, and a simple shell script is created in its place, maintaining the symbolic link in your `$PATH`, with the following content:

```
#!/bin/sh

[ -f "/path/to/$APPIMAGE.env" ] && . "/path/to/$APPIMAGE.env"
[ -f "/path/to/$APPIMAGE.sandbox" ] && . "/path/to/$APPIMAGE.sandbox"

exec "/path/to/$APPIMAGE.real" "$@"
```

As you can see, the script pulls instructions from both a `.env` file (the focus of this guide) and any `.sandbox` files created using the `--sandbox` option ([see the dedicated guide](./sandbox.md)).

As of version 11, "AM" sandboxes are "rootless" and are directly linked to the core functionality described here.

### The .env file
By default, the `.env` file contains only a few instructions—including those required to run AppImage packages that still depend on `libfuse2` in environments where that library is missing.

You can edit the file using the `--edit` flag, like so:

```
am --env --edit {APPNAME}
```

This will open the file in one of the supported editors (currently `vim` and `nano`, with the potential for others to be added in the future). To undo changes to the `.env` file, simply use the `--reset` flag, as follows:

```
am --env --reset {APPNAME}
```

### Undo everything
Use the `--undo` flag to undo everything, including configuration files for other options linked to this option (for example, `--sandbox`), as follows:
```
am --env --undo {APPNAME}
```
The .env and .sandbox files, as well as the wrapper, will be removed, and the AppImage will be renamed back to its original name (without the .real extension).

### Benefits and impact on installations
Should you choose to perform a reinstallation, the `.env` and `.sandbox` files will be preserved, as will the automation process established by the `--env` flag.

By default, starting with version 11, "AM" will automatically execute `--env` for all AppImages that are found to depend on `libfuse2` at the time of installation. This is an excellent alternative to the `nolibfuse` option; it preserves the integrity of the original AppImage without wasting resources ([see the guide dedicated to the `nolibfuse` option](./nolibfuse.md)).

------------------------------------------------------------------------

| [Back to "Guides and tutorials"](../../README.md#guides-and-tutorials) | [Back to "Main Index"](../../README.md#main-index) | ["Portable Linux Apps"](https://portable-linux-apps.github.io/) | [ "AppMan" ](https://github.com/ivan-hc/AppMan) |
| - | - | - | - |

------------------------------------------------------------------------
