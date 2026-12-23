import time

from atspi_smoke import collect, launch, stop, wait_for, window_extents


def verify_window_size_restart(env):
    def shown_size():
        frame = next(iter(collect(app, role="frame")), None)
        extents = frame and window_extents(frame)
        return (extents.width, extents.height) if extents else None

    def settled_size():
        size = shown_size()
        for _ in range(5):
            time.sleep(0.1)
            if shown_size() != size:
                return None
        return size

    process, app = launch(env)
    try:
        before = wait_for(settled_size, "the window never settled")
        stop(process)
        process, app = launch(env)
        after = wait_for(settled_size, "the restarted window never settled")
        assert after == before, f"the window was {before} and came back at {after}"
        print(f"OK: the window stays {before} across a restart")
    finally:
        stop(process)
