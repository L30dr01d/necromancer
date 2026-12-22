# Agent instructions

Never run tests locally. Run all tests exclusively in GitHub Actions on disposable
GitHub-hosted macOS runners. This includes syntax checks, smoke tests and manual
service experiments. Never source the script for testing, bypass the CI guard,
or create daemons, plists or logs on a developer's Mac. Use static review locally.

Keep the runtime limited to Zsh and utilities shipped with macOS. Keep tests
in the Python standard library and clean up every CI-created service and file.
