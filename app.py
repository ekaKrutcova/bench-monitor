"""
bench_monitor — FastAPI dashboard for remote Windows test machines.

Run:
    pip install -r requirements.txt
    uvicorn app:app --reload --port 8000

Then open http://localhost:8000
"""
from __future__ import annotations

import json
import subprocess
from pathlib import Path

from fastapi import FastAPI, HTTPException
from fastapi.responses import HTMLResponse, JSONResponse
from fastapi.staticfiles import StaticFiles

BASE_DIR     = Path(__file__).parent
RESULTS_FILE = BASE_DIR / "results.json"
CONFIG_FILE  = BASE_DIR / "machines.json"
PS_SCRIPT    = BASE_DIR / "scripts" / "Get-MachineStatus.ps1"
TEMPLATES    = BASE_DIR / "templates"

app = FastAPI(title="Bench Monitor", version="0.1.0")


@app.get("/", response_class=HTMLResponse)
def dashboard() -> HTMLResponse:
    html = (TEMPLATES / "dashboard.html").read_text(encoding="utf-8")
    return HTMLResponse(html)


@app.get("/api/machines")
def get_machines() -> JSONResponse:
    """Return the latest collected machine status."""
    if not RESULTS_FILE.exists():
        return JSONResponse({"collected_at": None, "machines": []})
    data = json.loads(RESULTS_FILE.read_text(encoding="utf-8"))
    return JSONResponse(data)


@app.get("/api/config")
def get_config() -> JSONResponse:
    """Return the monitor config (list of machines, tools, env vars)."""
    if not CONFIG_FILE.exists():
        raise HTTPException(404, "machines.json not found")
    return JSONResponse(json.loads(CONFIG_FILE.read_text(encoding="utf-8")))


@app.post("/api/refresh")
def refresh() -> JSONResponse:
    """Trigger the PowerShell collector. Only runs on Windows hosts with pwsh available."""
    if not PS_SCRIPT.exists():
        raise HTTPException(500, f"Collector not found: {PS_SCRIPT}")
    try:
        proc = subprocess.run(
            ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(PS_SCRIPT)],
            capture_output=True, text=True, timeout=120,
        )
        return JSONResponse({
            "ok":      proc.returncode == 0,
            "stdout":  proc.stdout[-4000:],
            "stderr":  proc.stderr[-2000:],
        })
    except FileNotFoundError:
        raise HTTPException(500, "powershell.exe not found on this host")
    except subprocess.TimeoutExpired:
        raise HTTPException(504, "Collector timed out after 120s")
