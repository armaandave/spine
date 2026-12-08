"""Threads and Django's database connections, which production has few of."""

from concurrent.futures import ThreadPoolExecutor
from functools import partial

from django.db import connections


def _run_and_close_connections(fn, *args, **kwargs):
    try:
        return fn(*args, **kwargs)
    finally:
        # Request teardown only closes the request thread's connections. Provider
        # workers need their own teardown to return borrowed PostgreSQL pool slots,
        # including work finishing after the response deadline or an exception.
        connections.close_all()


class DatabaseThreadPoolExecutor(ThreadPoolExecutor):
    """Return worker connections after every task, leaving the caller's alone."""

    def submit(self, fn, /, *args, **kwargs):
        return super().submit(partial(_run_and_close_connections, fn, *args, **kwargs))


def give_back_connections():
    """Give this thread's connections back while it waits on something else.

    The next query borrows one again. One in a transaction is kept.
    """
    for connection in connections.all(initialized_only=True):
        if not connection.in_atomic_block:
            connection.close()
