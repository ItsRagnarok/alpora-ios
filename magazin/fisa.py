"""Fills in the App Store page of the version in preparation. Never submits anything."""
from asc import APP, ApiError, call, draft_version, get, get_or_none, patch

NOTES = open("magazin/note-verificator.txt", encoding="utf-8").read().strip()
# Sherpa is part of Alpora Pro, so it has no free section of its own.
REPLACE = {
    "\n\nALPORA PRO (abonament opțional)": "\n\nCOMUNITATE\n• Postări cu poze, aprecieri și comentarii\n• Expediții organizate de membri\n\nALPORA PRO (abonament opțional)",
    "SHERPA AI\n• Întrebi despre trasee, echipament și pregătirea turei\n\n": "",
    "• Sherpa AI fără limită zilnică": "• Sherpa AI, asistentul care îți răspunde la întrebări despre trasee și aplicație",
}
failed = []


def step(name, fn):
    try:
        print(name, "→", fn() or "ok", flush=True)
    except ApiError as e:
        failed.append(name)
        print(name, "→ EROARE", e, flush=True)


version = draft_version()
info = next(i for i in get(f"/v1/apps/{APP}/appInfos") if (i["attributes"].get("state") or "") != "READY_FOR_DISTRIBUTION")

step("Drepturi de conținut", lambda: patch("apps", APP, {"contentRightsDeclaration": "USES_THIRD_PARTY_CONTENT"}) and "ok")


def privacy_url():
    for loc in get(f"/v1/appInfos/{info['id']}/appInfoLocalizations"):
        patch("appInfoLocalizations", loc["id"], {"privacyPolicyUrl": "https://alpora.ro/info/confidentialitate"})


def age():
    d = get(f"/v1/appInfos/{info['id']}/ageRatingDeclaration")
    none = ["alcoholTobaccoOrDrugUseOrReferences", "contests", "gamblingSimulated", "gunsOrOtherWeapons",
            "medicalOrTreatmentInformation", "profanityOrCrudeHumor", "sexualContentGraphicAndNudity",
            "sexualContentOrNudity", "horrorOrFearThemes", "matureOrSuggestiveThemes",
            "violenceCartoonOrFantasy", "violenceRealistic", "violenceRealisticProlongedGraphicOrSadistic"]
    no = ["advertising", "gambling", "lootBox", "healthOrWellnessTopics", "messagingAndChat", "parentalControls",
          "ageAssurance", "unrestrictedWebAccess", "socialMedia"]
    # User content: public expeditions and profiles. Location: shared live with chosen friends and contacts.
    attrs = {**{k: "NONE" for k in none}, **{k: False for k in no}, "userGeneratedContent": True}
    known = d["attributes"]
    if "sharedLocation" in known:
        attrs["sharedLocation"] = True
    if "datingAndRelationships" in known:
        attrs["datingAndRelationships"] = False
    # The terms ask for at least 16 years, so the rating may not be lower.
    attrs["ageRatingOverrideV2"] = "SIXTEEN_PLUS"
    patch("ageRatingDeclarations", d["id"], {k: v for k, v in attrs.items() if k in known})


def description():
    out = []
    for loc in get(f"/v1/appStoreVersions/{version['id']}/appStoreVersionLocalizations"):
        text = loc["attributes"]["description"] or ""
        new = text
        for old, fresh in REPLACE.items():
            if not (fresh and fresh in new):
                new = new.replace(old, fresh)
        if new != text:
            text = new
            patch("appStoreVersionLocalizations", loc["id"], {"description": text})
        out.append(f"{loc['attributes']['locale']} {len(text)} caractere\n{text}\n")
    return "\n".join(out)


def review():
    attrs = {"notes": NOTES}
    d = get_or_none(f"/v1/appStoreVersions/{version['id']}/appStoreReviewDetail")
    if d:
        patch("appStoreReviewDetails", d["id"], attrs)
    else:
        raise ApiError("lipsesc datele de contact")


def countries():
    if get_or_none(f"/v1/apps/{APP}/appAvailabilityV2"):
        return "erau deja alese"
    ids = [t["id"] for t in get("/v1/territories", limit=200)]
    call("POST", "/v2/appAvailabilities", {
        "data": {"type": "appAvailabilities", "attributes": {"availableInNewTerritories": True},
                 "relationships": {"app": {"data": {"type": "apps", "id": APP}},
                                   "territoryAvailabilities": {"data": [{"type": "territoryAvailabilities", "id": "${%s}" % i} for i in ids]}}},
        "included": [{"type": "territoryAvailabilities", "id": "${%s}" % i, "attributes": {"available": i != "CHN"},
                      "relationships": {"territory": {"data": {"type": "territories", "id": i}}}} for i in ids]})
    return f"{len(ids) - 1} țări, fără China (ca la abonamente)"


step("Link confidențialitate", privacy_url)
step("Vârstă", age)
step("Descriere", description)
step("Note pentru verificator", review)
step("Țări", countries)
print("Vârstă calculată:", [i["attributes"].get("appStoreAgeRating") for i in get(f"/v1/apps/{APP}/appInfos")])
raise SystemExit("Nereușite: " + ", ".join(failed) if failed else 0)
