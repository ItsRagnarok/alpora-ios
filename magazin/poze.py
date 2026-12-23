"""Uploads the store pictures and picks the build. Never submits anything."""
import glob, hashlib, os, time, urllib.request
from asc import APP, call, draft_version, get

BUILD = open("magazin/versiune.txt").read().strip()
version = draft_version()

builds = get("/v1/builds", **{"filter[app]": APP, "filter[version]": BUILD, "filter[processingState]": "VALID"})
if not builds:
    raise SystemExit(f"Versiunea {BUILD} nu e încă gata la Apple")
call("PATCH", f"/v1/appStoreVersions/{version['id']}/relationships/build", {"data": {"type": "builds", "id": builds[0]["id"]}})
print("Versiune aleasă:", BUILD)

files = sorted(glob.glob("magazin/poze/*.png"))
assert 3 <= len(files) <= 10
for loc in get(f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations"):
    sets = get(f"/v1/appStoreVersionLocalizations/{loc['id']}/appScreenshotSets")
    chosen = next((s for s in sets if s["attributes"]["screenshotDisplayType"] == "APP_IPHONE_67"), None)
    if not chosen:
        chosen = call("POST", "/v1/appScreenshotSets", {"data": {
            "type": "appScreenshotSets", "attributes": {"screenshotDisplayType": "APP_IPHONE_67"},
            "relationships": {"appStoreVersionLocalization": {"data": {"type": "appStoreVersionLocalizations", "id": loc["id"]}}}}})["data"]
    # Only pictures of this draft page, from an earlier run.
    for old in get(f"/v1/appScreenshotSets/{chosen['id']}/appScreenshots"):
        call("DELETE", f"/v1/appScreenshots/{old['id']}")
    ids = []
    for path in files:
        data = open(path, "rb").read()
        shot = call("POST", "/v1/appScreenshots", {"data": {
            "type": "appScreenshots", "attributes": {"fileName": os.path.basename(path), "fileSize": len(data)},
            "relationships": {"appScreenshotSet": {"data": {"type": "appScreenshotSets", "id": chosen["id"]}}}}})["data"]
        for op in shot["attributes"]["uploadOperations"]:
            req = urllib.request.Request(op["url"], method=op["method"], data=data[op["offset"]:op["offset"] + op["length"]],
                                         headers={h["name"]: h["value"] for h in op["requestHeaders"]})
            urllib.request.urlopen(req, timeout=120).read()
        call("PATCH", f"/v1/appScreenshots/{shot['id']}", {"data": {
            "type": "appScreenshots", "id": shot["id"],
            "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}})
        ids.append(shot["id"])
    call("PATCH", f"/v1/appScreenshotSets/{chosen['id']}/relationships/appScreenshots",
         {"data": [{"type": "appScreenshots", "id": i} for i in ids]})
    for _ in range(40):
        states = [s["attributes"]["assetDeliveryState"] for s in get(f"/v1/appScreenshotSets/{chosen['id']}/appScreenshots")]
        if all(s["state"] in ("COMPLETE", "FAILED") for s in states):
            break
        time.sleep(5)
    print(loc["attributes"]["locale"], [(s["state"], s.get("errors") or "") for s in states])
    if any(s["state"] != "COMPLETE" for s in states):
        raise SystemExit("Unele poze nu au fost acceptate")
