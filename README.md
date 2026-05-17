# Bench Monitor

A draft app for monitoring remote Windows test machines used by the QA team.

Two ways to use it:

1. **PowerShell collector** — advanced users run `Get-MachineStatus.ps1` and get raw JSON.
2. **Web dashboard** — everyone else opens the FastAPI page in the browser and sees status cards.

Both work off the same `machines.json` config and the same `results.json` output, so the dashboard is just a viewer on top of the script.

---

## What it shows per machine

- `online` / `degraded` / `offline` status based on port reachability
- SSH / RDP / WinRM port checks
- Uptime, CPU load, memory used, free disk
- Environment variables (configurable list)
- Installed tool versions (Python, Node, Git, .NET, Java, Chrome, PowerShell — configurable)
- Any collection errors

---

## Project layout

```
bench_monitor/
├── app.py                       FastAPI server
├── machines.json                Hosts + tools + env vars to check
├── results.json                 Latest collection (mock data included for the demo)
├── requirements.txt
├── README.md
├── scripts/
│   └── Get-MachineStatus.ps1    PowerShell collector
└── templates/
    └── dashboard.html           Dashboard UI
```

---

## Quick start — dashboard only (mock data)

We use a virtual environment so nothing gets installed system-wide.

**First-time setup:**

```powershell
cd C:\Users\neldo\Documents\Claude\Projects\bench_monitor

# create the venv
python -m venv .venv

# activate it
.\.venv\Scripts\Activate.ps1

# install dependencies INTO the venv
python -m pip install --upgrade pip
python -m pip install -r requirements.txt

# run the app
uvicorn app:app --reload --port 8000
```

Open <http://localhost:8000>. You'll see the 4 mock machines from `results.json`.

> If activation fails with *"running scripts is disabled on this system"*, run this once per user:
> `Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned`

**Every subsequent run:**

```powershell
cd C:\Users\neldo\Documents\Claude\Projects\bench_monitor
.\.venv\Scripts\Activate.ps1
uvicorn app:app --reload --port 8000
```

Type `deactivate` to leave the venv.

---

## Quick start — collect real data

1. Edit `machines.json` and add your hosts under `machines`. Adjust `tools_to_check` and `env_vars_to_show` to taste.
2. Make sure each target Windows machine has the **OpenSSH Server** feature installed and running on port 22 (Settings → Apps → Optional Features → "OpenSSH Server").
3. On your workstation, set the password via env var so it isn't stored on disk:

   ```powershell
   $env:BENCH_PASS = "yourPassword"
   ```

4. Run the collector:

   ```powershell
   cd scripts
   .\Get-MachineStatus.ps1
   ```

   First run will install the `Posh-SSH` module. It writes `..\results.json`.
5. Refresh the dashboard — or click the **Refresh** button, which runs the collector for you.

---

## Endpoints

| Method | Path             | Purpose                                    |
| ------ | ---------------- | ------------------------------------------ |
| GET    | `/`              | Dashboard UI                               |
| GET    | `/api/machines`  | Latest results from `results.json`         |
| GET    | `/api/config`    | Current `machines.json`                    |
| POST   | `/api/refresh`   | Runs `Get-MachineStatus.ps1`, returns logs |

---

## Notes on this draft

- The PowerShell script uses **SSH password auth** via `Posh-SSH`, matching the auth mode you picked. If you later move to key-based auth, swap `New-SSHSession -Credential` for `-KeyFile`.
- All credentials are read from `$env:BENCH_PASS` or prompted — nothing is written to disk.
- The dashboard auto-reloads `results.json` every 30s, so if you have the collector running on a cron / scheduled task, the page stays fresh on its own.
- This is a draft — easy next steps:
  - Per-machine credentials in `machines.json` instead of one shared password
  - Historical data + sparkline charts (write each collection to a SQLite DB)
  - Alerting (Slack/Teams webhook when a machine flips to offline)
  - Run the collector on a schedule via Windows Task Scheduler
