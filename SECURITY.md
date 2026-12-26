# Reporting a security or privacy issue

Please use **Security → Report a vulnerability** on this repository for private disclosure. If private reporting is unavailable, open a public issue asking for a private channel without describing the vulnerability. Do not paste logs, credentials, machine paths, raw session data or unredacted screenshots. A minimal reproduction with fictional records is ideal. This is a community tech demo, not a managed service with a support SLA.

## Before you share

- The eye (⌘K) masks labels, not usage readings or every model. The screenshot generator uses isolated examples; normal diagnostics and `--render-qa` do not. Treat those as private.
- Do not upload databases, rollouts, shell history, `.env` files, SSH aliases, provider snapshots, configuration backups, or `dist` and `.build` directories. Revoke an exposed key at its issuer, even if you already removed a post.
- The default dashboard reads local agent records. Opening the menu or Costs & limits can ask installed Codex and Claude clients for account information. Only add trusted SSH aliases: a saved watcher will run the bundled collector on that account. Use `--local-only` to suppress remote watching and account checks. This flag is not a sandbox for optional tools you run separately.
- An agent authorized to edit settings can change your system. Start with read-only tools. Review exact targets, background connections and rollback before enabling any write. The local recovery directory can contain prior editor settings. Never send it to a model or attach it to a report.

For details see [Agent setup](Watchers/AGENT_SETUP.md) and [Remote monitoring](Watchers/README.md).
