"""Windows helpers for finding and measuring the MapleStory Worlds client."""

from __future__ import annotations

from dataclasses import dataclass
from typing import Optional, Tuple

import psutil
import win32gui
import win32process


@dataclass
class GameWindow:
    hwnd: int
    title: str
    process: str
    left: int
    top: int
    width: int
    height: int


def _client_rect(hwnd: int) -> Tuple[int, int, int, int]:
    _, _, right, bottom = win32gui.GetClientRect(hwnd)
    left, top = win32gui.ClientToScreen(hwnd, (0, 0))
    return left, top, max(1, right), max(1, bottom)


def _process_name(pid: int) -> str:
    try:
        return psutil.Process(pid).name().lower()
    except Exception:
        return ""


def find_game_window(
    process_name: str = "msw.exe",
    title_contains: Optional[str] = None,
) -> Optional[GameWindow]:
    """Return the first visible top-level window owned by process_name."""
    process_name = (process_name or "").lower()
    title_contains = (title_contains or "").lower()
    found: list[GameWindow] = []

    def callback(hwnd: int, _extra) -> bool:
        if not win32gui.IsWindowVisible(hwnd):
            return True
        title = win32gui.GetWindowText(hwnd) or ""
        if title_contains and title_contains not in title.lower():
            return True
        _, pid = win32process.GetWindowThreadProcessId(hwnd)
        name = _process_name(pid)
        if process_name and name != process_name:
            return True
        left, top, width, height = _client_rect(hwnd)
        if width < 320 or height < 240:
            return True
        found.append(GameWindow(hwnd, title, name, left, top, width, height))
        return False

    try:
        win32gui.EnumWindows(callback, None)
    except Exception:
        return None
    return found[0] if found else None
