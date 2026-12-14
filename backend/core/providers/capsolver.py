"""CapSolver's synchronous ImageToText API. Credentials stay in the worker environment."""

import base64
import os
import re

import httpx


class CapSolverError(Exception):
    pass


def solve_image(image):
    key = os.environ.get("CAPSOLVER_API_KEY", "").strip()
    if not key:
        raise CapSolverError("Set CAPSOLVER_API_KEY on the checks worker")
    if not image or len(image) > 1_000_000:
        raise CapSolverError("Invalid CAPTCHA image")
    try:
        # A separate client keeps DMV cookies and plate data away from CapSolver.
        with httpx.Client(timeout=30, follow_redirects=False) as client:
            response = client.post(
                "https://api.capsolver.com/createTask",
                json={
                    "clientKey": key,
                    "task": {
                        "type": "ImageToTextTask",
                        "module": "common",
                        "body": base64.b64encode(image).decode("ascii"),
                    },
                },
            )
            response.raise_for_status()
            payload = response.json()
    except (httpx.HTTPError, ValueError):
        raise CapSolverError("CAPTCHA solver unavailable") from None
    if not isinstance(payload, dict) or payload.get("errorId") != 0:
        raise CapSolverError("CAPTCHA solver rejected the task")
    solution = payload.get("solution")
    answer = solution.get("text") if isinstance(solution, dict) else None
    if (
        payload.get("status") != "ready"
        or not isinstance(answer, str)
        or not re.fullmatch(r"[A-Za-z0-9]{1,8}", answer.strip())
    ):
        raise CapSolverError("CAPTCHA solver returned an invalid answer")
    return answer.strip()
