"""Hide/Show must change floating pixels while preserving the underlying page or process."""

import os
import subprocess
import time

from atspi_smoke import (collect, launch, named, raw_control_json, stop,
                         wait_for, window_extents, window_list, window_tree, sidebar_column)
from x11_capture import capture


def verify_overlay_visual(env, state):
    process, app = launch(env)
    try:
        window = next(row["id"] for row in window_list(env) if row["open"])
        session = window_tree(env, window)["workspaces"][0]["sessions"][0]["id"]
        scale = int(env.get("GDK_SCALE", "1"))
        artifacts = os.environ.get("AGTERM_UI_ARTIFACT_DIR", state)
        os.makedirs(artifacts, exist_ok=True)
        pages = os.path.join(state, "overlay-pages")
        os.makedirs(pages, exist_ok=True)
        page = os.path.join(pages, "marker.html")
        with open(page, "w", encoding="utf-8") as file:
            file.write('<title>Overlay visual marker</title><body style="background:#ff00ff;margin:0"></body>')

        def request(cmd, args=None, target=session):
            result = raw_control_json(env, {"cmd": cmd, "target": target,
                                           "args": dict(args or {}, window=window)})
            assert result["ok"], result
            return result.get("result", {})

        def session_row(target=session):
            return next(row for workspace in window_tree(env, window)["workspaces"]
                        for row in workspace["sessions"] if row["id"] == target)

        def picture(case, point):
            time.sleep(0.3)
            clients = subprocess.check_output(
                ["xdotool", "search", "--onlyvisible", "--pid", str(process.pid)], text=True).splitlines()
            origin = dict(line.split("=", 1) for line in subprocess.check_output(
                ["xdotool", "getwindowgeometry", "--shell", clients[-1]], text=True).splitlines())
            shot = capture(os.path.join(artifacts, f"overlay-{case}-{scale}x.png"))
            x = int(origin["X"]) + int(point[0] * scale)
            y = int(origin["Y"]) + int(point[1] * scale)
            offset = y * shot.get_rowstride() + x * 3
            return tuple(shot.get_pixels()[offset:offset + 3])

        def marker_size(case):
            shot = capture(os.path.join(artifacts, f"overlay-{case}-{scale}x.png"))
            pixels, stride = shot.get_pixels(), shot.get_rowstride()
            runs = [pixels[start:start + stride].count(bytes((255, 0, 255))) for start in range(0, len(pixels), stride)]
            return max(runs) / scale, sum(run > 100 for run in runs) / scale

        def resize_window(width, height):
            request("window.resize", {"width": width, "height": height}, window)

            def resized():
                outer = window_extents(collect(app, role="frame")[0])
                return abs(outer.width - width) < 3 and abs(outer.height - height) < 3

            wait_for(resized, f"window did not become {width}x{height}")
            time.sleep(0.5)

        def follows_window(case):
            cards = {}
            for width, height in ((1000, 700), (1300, 800), (900, 600)):
                resize_window(width, height)
                cards[width] = marker_size(f"{case}-{width}")[0]
            for width in (1000, 1300):
                assert abs(cards[width] - cards[900] - 0.7 * (width - 900)) < 3, (
                    f"{case} did not keep its share of the window through a resize: {cards}")

        for kind in ("html", "program"):
            for geometry in ("percent", "points"):
                options = {"sizePercent": 70}
                if geometry == "points":
                    options.update(width=420, height=260)
                if kind == "html":
                    options.update(html=page, cwd=pages)
                else:
                    options.update(command="printf retained-overlay-process; exec sleep 3600",
                                   color="#ff00ff")
                request("session.overlay.open", options)
                if kind == "html":
                    wait_for(lambda: session_row().get("htmlOverlays", [{}])[0].get("state") == "loaded",
                             "marker page did not load")
                else:
                    wait_for(lambda: "retained-overlay-process" in request("session.overlay.text").get("text", ""),
                             "overlay program did not start")
                    wait_for(lambda: named(app, "Floating terminal overlay"), "program card did not appear")
                outer = window_extents(collect(app, role="frame")[0])
                sidebar = sidebar_column(app)
                # WebKit's document coordinates belong to its child view. Sample the deck center
                # from GTK's window/column geometry instead; both card layouts are centered there.
                point = ((outer.width + sidebar.x + sidebar.width) / 2, outer.height / 2)
                case = kind + "-" + geometry
                before = picture(case + "-visible", point)
                assert before[0] > 220 and before[1] < 35 and before[2] > 220, (case, before)
                request("session.overlay.hide")
                hidden = picture(case + "-hidden", point)
                assert max(abs(a - b) for a, b in zip(before, hidden)) > 30, (
                    f"{case} still paints after Hide: {before} -> {hidden}")
                if kind == "program":
                    assert "retained-overlay-process" in request("session.overlay.text")["text"]
                request("session.overlay.show")
                shown = picture(case + "-shown", point)
                assert max(abs(a - b) for a, b in zip(before, shown)) <= 2, (
                    f"{case} did not restore its pixels: {before} -> {shown}")
                if geometry == "percent":
                    follows_window(case)
                request("session.overlay.close")
        request("sidebar.panel.open", {"html": page, "height": 340})
        pages_drawn = {}
        for height in (860, 600, 500):
            resize_window(1000, height)
            pages_drawn[height] = marker_size(f"panel-{height}")[1]
        listed = sidebar_column(app).height
        assert abs(pages_drawn[860] - 340) < 10 and abs(pages_drawn[600] - pages_drawn[500] - 100) < 3 and abs(listed - 160) < 3, (
            f"the page is {pages_drawn} px high and leaves the session list {listed}")
        request("window.zoom", target=window)
        request("sidebar.panel.height", {"height": 500})
        wait_for(lambda: marker_size("panel-maximized")[1] > 450, "the height command did not resize the page")
        request("window.zoom", target=window)
        wait_for(lambda: window_extents(collect(app, role="frame")[0]).height < 700, "the window stayed maximized")
        restored = window_extents(collect(app, role="frame")[0]).height
        assert abs(restored - 500) < 3, f"the panel made a 500 px window come back {restored} px high"
        request("sidebar.panel.close")
        resize_window(1000, 700)
        covered, other, _ = (request("session.new", {"name": name})["id"] for name in ("covered", "other", "shown"))
        request("session.overlay.open", {"command": "printf ready; exec sleep 3600", "color": "#ff00ff"}, covered)
        wait_for(lambda: "ready" in request("session.overlay.text", target=covered).get("text", ""),
                 "the hidden session's overlay did not start")
        covering = picture("full-size-hidden", point)
        assert max(abs(a - b) for a, b in zip(before, covering)) > 30, (
            f"the overlay shows before its session is selected: {covering}")
        # A hidden deck page is left blank only if it changes again after the layout that opening the overlay causes.
        request("session.move", {"to": "top"}, other)
        time.sleep(0.5)
        request("session.select", target=covered)
        shown = picture("full-size-shown", point)
        assert max(abs(a - b) for a, b in zip(before, shown)) <= 2, (
            f"a full-size overlay stayed blank once its session was selected: {before} -> {shown}")
        request("session.overlay.open", {"html": page, "cwd": pages, "sizePercent": 30, "chromeless": True}, other)
        wait_for(lambda: session_row(other).get("htmlOverlays", [{}])[0].get("state") == "loaded",
                 "the hidden session's page did not load")
        request("session.select", target=other)
        time.sleep(0.5)
        drawn, asked = marker_size("page-opened-hidden"), session_row(other)
        assert all(abs(got - asked[axis]) < 4 for got, axis in zip(drawn, ("overlayWidth", "overlayHeight"))), (
            f"a page opened in a hidden session is {drawn} px, not {asked['overlayWidth']}x{asked['overlayHeight']}")
        request("session.select", target=covered)
        request("session.overlay.close", target=covered)
        request("session.split", {"mode": "on"}, covered)
        request("session.overlay.open", {"html": page, "cwd": pages, "pane": "left"}, covered)
        wait_for(lambda: session_row(covered).get("htmlOverlays", [{}])[0].get("state") == "loaded",
                 "the left pane's page did not load")
        outer, sidebar = window_extents(collect(app, role="frame")[0]), sidebar_column(app)
        left = sidebar.x + sidebar.width
        point = (left + (outer.width - left) / 4, outer.height / 2)
        request("session.focus", {"pane": "left"}, covered)
        focused = picture("pane-page-focused", point)
        assert max(abs(a - b) for a, b in zip(before, focused)) <= 2, (
            f"the focused pane's page is dimmed: {before} -> {focused}")
        request("session.focus", {"pane": "right"}, covered)
        unfocused = picture("pane-page-unfocused", point)
        assert max(abs(a - b) for a, b in zip(before, unfocused)) > 30, (
            f"the unfocused pane's page is not dimmed: {before} -> {unfocused}")
        request("session.overlay.open", {"html": page, "cwd": pages, "sizePercent": 30}, covered)
        behind = picture("pane-page-behind-card", point)
        assert max(abs(a - b) for a, b in zip(unfocused, behind)) < 20, (
            f"a page behind a floating page is dimmed twice: {unfocused} -> {behind}")
        request("session.overlay.close", target=covered)
        request("dashboard", {"targets": [covered]}, None)
        time.sleep(0.5)
        subprocess.run(["xdotool", "key", "--clearmodifiers", "Left"], check=True)
        subprocess.run(["xdotool", "key", "--clearmodifiers", "Return"], check=True)
        wait_for(lambda: not session_row(covered).get("splitFocused"), "the dashboard did not enter the left pane")
        entered = picture("pane-page-entered", point)
        assert max(abs(a - b) for a, b in zip(before, entered)) <= 2, (
            f"the page of the pane entered from the dashboard is dimmed: {before} -> {entered}")
        print(f"OK: floating HTML and program overlays hide and restore pixels at {scale}x without losing content")
    finally:
        stop(process)
