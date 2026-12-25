"""Exercise generated files only, with no web server or network fallback."""
import csv
import sys
from pathlib import Path

from playwright.sync_api import sync_playwright
from tools.testkit import guard_browser_errors


with Path(sys.argv[1]).open(newline="", encoding="utf-8") as stream:
    rows = list(csv.DictReader(stream))
    rates = [(r["Measured GB/day"], r["Legacy GB/day"]) for r in rows]
    assert rates[:4] == [
        ("unknown", "0.700"),  # 512 GB over 731 inclusive days
        ("unknown", "unknown"),  # bridge
        ("0.614", "unknown"),
        ("1.229", "unknown"),
    ], rates
    assert rows[1]["Estimated bridge units"] == "100"
    assert rows[1]["Estimated bridge GB/day"] == "0.055"
    assert rows[1]["Observed GB/day"] == "unknown"

with sync_playwright() as playwright:
    browser = playwright.chromium.launch()
    for width in (360, 1440):
        context = browser.new_context(viewport={"width": width, "height": 850}, offline=True)
        attempts = []

        def block(route):
            if route.request.url.startswith("file:"):
                route.continue_()
            else:
                attempts.append(route.request.url)
                route.abort()

        context.route("**/*", block)
        page = context.new_page()
        for index, name in enumerate(sys.argv[2:]):
            with guard_browser_errors(page):
                page.goto(Path(name).as_uri())
                assert not attempts, attempts
                assert page.locator("script").count() == 0
                assert page.locator("svg.measured, svg .measured").first.is_visible()
                assert page.locator("svg .measured").first.bounding_box()["width"] > 0
                assert page.evaluate("document.body.scrollWidth <= window.innerWidth")
                assert page.locator("td").evaluate_all(
                    """cells => cells.every(c => c.scrollWidth <= c.clientWidth + 1 &&
                       parseFloat(getComputedStyle(c).fontSize) >= 16)"""
                )
                body = page.locator("body").inner_text()
                assert "<script>alert(1)</script>" in body
                assert "1970-01-01T23:00:00Z" in body
                if index == 0:
                    assert page.locator("svg .legacy").is_visible()
                    assert "1968-01-01 → 1969-12-31" in body
                    assert "FAKE-SAVED" in body
                elif index == 3:
                    assert page.locator("svg .estimated").is_visible()
                    assert "Estimated bridge" in body and "Estimated 0.055" in body
                    assert "Lifetime 1,000,110" in body
                elif index == 2:
                    marks = page.locator("svg .measured")
                    assert marks.count() == 3
                    for i in range(2):
                        left = marks.nth(i).bounding_box()
                        right = marks.nth(i + 1).bounding_box()
                        assert left["x"] + left["width"] < right["x"]
                    assert "FAKE missing" in body
                else:
                    assert "FAKE legacy" not in body
                    assert "Estimated delta 150" in body and "Estimated 0.922" in body
                    assert "Estimated share of crossing intervals 50 units" in body
                    assert page.locator("svg .estimated").is_visible()
                    assert "Delta 100" in body and "unallocated" in body
                    assert "Measured 0.051 GB" in body
                    assert page.locator("tbody tr").count() == 1
        context.close()
    browser.close()
print("Offline report checks passed at 360 and 1440 px with zero external attempts.")
