"""App Store Connect: small client shared by the store scripts. The job log is public, so
nothing about the contact person or the demo password is ever printed."""
import json, os, time, urllib.error, urllib.parse, urllib.request
import jwt

APP = "6850689057"
_now = int(time.time())
_token = jwt.encode(
    {"iss": os.environ["ASC_ISSUER_ID"].strip(), "iat": _now, "exp": _now + 1100, "aud": "appstoreconnect-v1"},
    os.environ["ASC_KEY_P8"], algorithm="ES256", headers={"kid": os.environ["ASC_KEY_ID"].strip()})


class ApiError(Exception):
    pass


def call(method, path, body=None, **params):
    url = path if path.startswith("http") else "https://api.appstoreconnect.apple.com" + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, method=method, data=json.dumps(body).encode() if body else None,
                                 headers={"Authorization": "Bearer " + _token, "Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            raw = r.read()
            return json.loads(raw) if raw else {}
    except urllib.error.HTTPError as e:
        try:
            why = "; ".join(f"{x.get('code')} {x.get('detail') or x.get('title')}" for x in json.load(e)["errors"])
        except Exception:
            why = ""
        raise ApiError(f"{method} {path.split('?')[0]} {e.code} {why}") from None


def get(path, **params):
    return call("GET", path, **params)["data"]


def get_or_none(path, **params):
    try:
        return get(path, **params)
    except ApiError as e:
        if " 404 " in str(e):
            return None
        raise


def patch(kind, id_, attributes=None, relationships=None):
    data = {"type": kind, "id": id_}
    if attributes:
        data["attributes"] = attributes
    if relationships:
        data["relationships"] = relationships
    return call("PATCH", f"/v1/{kind}/{id_}", {"data": data})


def draft_version():
    """The 2.0.0 version, only while it is still being prepared."""
    for v in get(f"/v1/apps/{APP}/appStoreVersions"):
        if v["attributes"]["appVersionState"] in ("PREPARE_FOR_SUBMISSION", "DEVELOPER_REJECTED", "REJECTED", "METADATA_REJECTED"):
            return v
    raise SystemExit("Nicio versiune în pregătire")
