#!/usr/bin/env python3
"""Measure real macOS process footprints for a North Browser instance.

Uses libproc (`proc_pid_rusage` -> ri_phys_footprint) and the system
responsibility API to attribute WebKit XPC helpers (WebContent, GPU,
Networking) to the app process. No estimates or fabricated numbers.

Usage: memory_probe.py <app-pid> [--json]
"""
import ctypes
import ctypes.util
import json
import os
import sys

libproc = ctypes.CDLL("/usr/lib/libproc.dylib")

PROC_PIDPATHINFO_MAXSIZE = 4096
RUSAGE_INFO_V4 = 4


class RusageInfoV4(ctypes.Structure):
    _fields_ = [
        ("ri_uuid", ctypes.c_ubyte * 16),
        ("ri_user_time", ctypes.c_uint64),
        ("ri_system_time", ctypes.c_uint64),
        ("ri_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_interrupt_wkups", ctypes.c_uint64),
        ("ri_pageins", ctypes.c_uint64),
        ("ri_wired_size", ctypes.c_uint64),
        ("ri_resident_size", ctypes.c_uint64),
        ("ri_phys_footprint", ctypes.c_uint64),
        ("ri_proc_start_abstime", ctypes.c_uint64),
        ("ri_proc_exit_abstime", ctypes.c_uint64),
        ("ri_child_user_time", ctypes.c_uint64),
        ("ri_child_system_time", ctypes.c_uint64),
        ("ri_child_pkg_idle_wkups", ctypes.c_uint64),
        ("ri_child_interrupt_wkups", ctypes.c_uint64),
        ("ri_child_pageins", ctypes.c_uint64),
        ("ri_child_elapsed_abstime", ctypes.c_uint64),
        ("ri_diskio_bytesread", ctypes.c_uint64),
        ("ri_diskio_byteswritten", ctypes.c_uint64),
        ("ri_cpu_time_qos_default", ctypes.c_uint64),
        ("ri_cpu_time_qos_maintenance", ctypes.c_uint64),
        ("ri_cpu_time_qos_background", ctypes.c_uint64),
        ("ri_cpu_time_qos_utility", ctypes.c_uint64),
        ("ri_cpu_time_qos_legacy", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_initiated", ctypes.c_uint64),
        ("ri_cpu_time_qos_user_interactive", ctypes.c_uint64),
        ("ri_billed_energy", ctypes.c_uint64),
        ("ri_serviced_energy", ctypes.c_uint64),
        ("ri_interval_max_phys_footprint", ctypes.c_uint64),
        ("ri_runnable_time", ctypes.c_uint64),
        ("ri_flags", ctypes.c_uint64),
    ]


def footprint(pid):
    usage = RusageInfoV4()
    status = libproc.proc_pid_rusage(
        ctypes.c_int(pid),
        ctypes.c_int(RUSAGE_INFO_V4),
        ctypes.byref(usage),
    )
    if status != 0:
        return None
    return int(usage.ri_phys_footprint)


def cpu_time(pid):
    usage = RusageInfoV4()
    status = libproc.proc_pid_rusage(
        ctypes.c_int(pid),
        ctypes.c_int(RUSAGE_INFO_V4),
        ctypes.byref(usage),
    )
    if status != 0:
        return None
    return (usage.ri_user_time + usage.ri_system_time) / 1e9


def pid_path(pid):
    buf = ctypes.create_string_buffer(PROC_PIDPATHINFO_MAXSIZE)
    length = libproc.proc_pidpath(ctypes.c_int(pid), buf, ctypes.c_uint32(len(buf)))
    if length <= 0:
        return ""
    return buf.value.decode("utf-8", "replace")


def all_pids():
    count = libproc.proc_listallpids(None, 0)
    if count <= 0:
        return []
    arr = (ctypes.c_int32 * (count + 64))()
    n = libproc.proc_listallpids(arr, ctypes.c_int32(ctypes.sizeof(arr)))
    return [int(arr[i]) for i in range(max(0, n)) if arr[i] > 0]


try:
    libsystem = ctypes.CDLL("/usr/lib/libSystem.B.dylib")
    responsibility_fn = libsystem.responsibility_get_pid_responsible_for_pid
    responsibility_fn.restype = ctypes.c_int
    responsibility_fn.argtypes = [ctypes.c_int]
except Exception:
    responsibility_fn = None


def responsible(pid):
    if responsibility_fn is None:
        return pid
    return int(responsibility_fn(ctypes.c_int(pid)))


def classify(path):
    if "WebContent" in path:
        return "webcontent"
    if "GPU" in path:
        return "gpu"
    if "Networking" in path:
        return "networking"
    if "WebKit" in path or "com.apple.WebKit" in path:
        return "webkit-helper"
    if "North" in path:
        return "app"
    return "other"


def collect(app_pid):
    owner = responsible(app_pid)
    result = {
        "app_pid": app_pid,
        "owner_pid": owner,
        "processes": [],
        "totals": {},
    }
    totals = {"app": 0, "webcontent": 0, "gpu": 0, "networking": 0, "webkit-helper": 0}
    for pid in all_pids():
        path = pid_path(pid)
        if not path:
            continue
        resp = responsible(pid)
        is_owned = pid == app_pid or resp == app_pid or (owner > 0 and owner != app_pid and resp == owner)
        if not is_owned:
            continue
        kind = classify(path)
        # Never attribute unrelated processes sharing a responsible owner.
        if kind == "other":
            continue
        if kind == "app" and pid != app_pid:
            continue
        fp = footprint(pid)
        if fp is None:
            continue
        cpu = cpu_time(pid)
        entry = {
            "pid": pid,
            "kind": kind,
            "footprint": fp,
            "cpu_seconds": cpu,
            "path": path,
        }
        result["processes"].append(entry)
        totals[kind] = totals.get(kind, 0) + fp
    result["totals"] = totals
    result["total"] = sum(totals.values())
    result["processes"].sort(key=lambda p: p["pid"])
    return result


def main():
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    app_pid = int(sys.argv[1])
    data = collect(app_pid)
    if "--json" in sys.argv:
        print(json.dumps(data, indent=2))
    else:
        for p in data["processes"]:
            mb = p["footprint"] / (1024 * 1024)
            print(f"{p['pid']:>7} {p['kind']:<14} {mb:8.1f} MB  {p['path']}")
        print("-" * 60)
        for kind, total in data["totals"].items():
            if total:
                print(f"{kind:<14} {total / (1024 * 1024):8.1f} MB")
        print(f"{'TOTAL':<14} {data['total'] / (1024 * 1024):8.1f} MB")
    return 0


if __name__ == "__main__":
    sys.exit(main())
