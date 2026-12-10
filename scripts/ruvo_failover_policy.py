"""Offline decision gate. Never makes network calls or promotes a server."""
from dataclasses import dataclass


@dataclass(frozen=True)
class Candidate:
    role: str
    api_healthy: bool
    database_healthy: bool
    release_verified: bool
    shared_database_verified: bool


def eligible(candidate: Candidate, *, old_writer_fenced: bool, promotion_approved: bool):
    return (candidate.role == "active" and candidate.api_healthy
            and candidate.database_healthy and candidate.release_verified
            and candidate.shared_database_verified and old_writer_fenced
            and promotion_approved)


def retry_allowed(method: str, path: str):
    # Only health probes; even legacy business GET routes may write.
    return method == "GET" and path in {"/health", "/health/db"}
