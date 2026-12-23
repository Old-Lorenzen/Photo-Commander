import sqlite3, json, plistlib, pathlib
from collections import defaultdict

home = pathlib.Path.home()
tax_path = home / "ApertureStudio/apple_scene_taxonomy.json"
tax = {int(k): v for k, v in json.loads(tax_path.read_text()).items() if v} if tax_path.exists() else {}

uri = "file:/Volumes/Master%20Foto%20Drive/Lorenzens%20Fotobibliotek.photoslibrary/database/Photos.sqlite?mode=ro"
conn = sqlite3.connect(uri, uri=True)
cur = conn.cursor()

pk_to_uuid = {}
trash_uuids = []
trash_files = []
dup_uuids = []
for pk, u, trash, hid, dup, zdir, zfn in cur.execute("SELECT Z_PK, ZUUID, ZTRASHEDSTATE, ZHIDDEN, ZDUPLICATEASSETVISIBILITYSTATE, ZDIRECTORY, ZFILENAME FROM ZASSET WHERE ZUUID IS NOT NULL"):
    u = u.upper()
    if trash == 1:
        trash_uuids.append(u)
        if zdir and zfn: trash_files.append({"uuid": u, "path": f"/Volumes/Master Foto Drive/Lorenzens Fotobibliotek.photoslibrary/originals/{zdir}/{zfn}"})
    elif hid == 0:
        pk_to_uuid[pk] = u
        if dup and dup > 0:
            dup_uuids.append(u)

attr_to_uuid = {}
uuid_words = defaultdict(list)
taken_by_me = []
imported_by_me = []

def extract_strings(obj, out):
    if isinstance(obj, str) and 2 <= len(obj) <= 60:
        out.append(obj.lower())
    elif isinstance(obj, list):
        for x in obj: extract_strings(x, out)
    elif isinstance(obj, dict):
        for v in obj.values(): extract_strings(v, out)

for apk, asset_pk, title, fname, loc_blob, imp in cur.execute("SELECT Z_PK, ZASSET, ZTITLE, ZORIGINALFILENAME, ZREVERSELOCATIONDATA, ZIMPORTEDBY FROM ZADDITIONALASSETATTRIBUTES"):
    u = pk_to_uuid.get(asset_pk)
    if not u: continue
    attr_to_uuid[apk] = u
    if imp in (1, 2): taken_by_me.append(u)
    elif imp == 3: imported_by_me.append(u)
    parts = []
    if title: parts.append(title.lower())
    if fname: parts.append(fname.lower())
    if loc_blob:
        try:
            pl = plistlib.loads(loc_blob)
            toks = []
            extract_strings(pl, toks)
            if toks: parts.append(" ".join(toks))
        except Exception:
            pass
    if parts:
        uuid_words[u].append(" ".join(parts))

scene_sets = defaultdict(set)
id_candidates = []
ma_to_uuid = {mpk: pk_to_uuid[apk] for mpk, apk in cur.execute("SELECT Z_PK, ZASSET FROM ZMEDIAANALYSISASSETATTRIBUTES") if apk in pk_to_uuid}
for apk, tpk, sid, ctype, conf in cur.execute("SELECT ZASSETATTRIBUTES, ZASSETATTRIBUTESFORTEMPORALSCENECLASSIFICATIONS, ZSCENEIDENTIFIER, ZCLASSIFICATIONTYPE, ZCONFIDENCE FROM ZSCENECLASSIFICATION"):
    u = attr_to_uuid.get(apk) or ma_to_uuid.get(tpk)
    if not u: continue
    if ctype == 8 and sid in (50000, 50001, 50003, 10002, 10021, 10023, 10024, 10025, 10026):
        id_candidates.append((conf, u))
    elif ctype == 0 and conf >= 0.20:
        words = tax.get(sid)
        if words:
            if conf >= 0.40 or "kvittering" in words:
                uuid_words[u].append(words)
            if conf >= 0.45:
                scene_sets[sid].add(u)

id_doc_uuids = set()
for _, u in sorted(id_candidates, reverse=True):
    id_doc_uuids.add(u)
    if len(id_doc_uuids) >= 2: break

person_map, person_keyface, person_det_type = {}, {}, {}
p_cols = {r[1] for r in cur.execute("PRAGMA table_info(ZPERSON)")}
key_col = "ZKEYFACE" if "ZKEYFACE" in p_cols else ("ZKEYFACEPICKPRIMARY" if "ZKEYFACEPICKPRIMARY" in p_cols else "NULL")
det_col = "ZDETECTIONTYPE" if "ZDETECTIONTYPE" in p_cols else "1"
for ppk, fn, dn, kfpk, dtype in cur.execute(f"SELECT Z_PK, ZFULLNAME, ZDISPLAYNAME, {key_col}, {det_col} FROM ZPERSON WHERE ZFACECOUNT >= 2"):
    nm = ((dn or "") or (fn or "")).strip()
    person_map[ppk] = nm.lower() if nm else ""
    person_det_type[ppk] = dtype or 1
    if kfpk: person_keyface[ppk] = kfpk

face_info, person_sets, person_best_face = {}, defaultdict(set), {}
f_cols = {r[1] for r in cur.execute("PRAGMA table_info(ZDETECTEDFACE)")}
cx_col = "ZCENTERX" if "ZCENTERX" in f_cols else "0.5"
cy_col = "ZCENTERY" if "ZCENTERY" in f_cols else "0.5"
sz_col = "ZSIZE" if "ZSIZE" in f_cols else "0.35"
for fpk, asset_pk, ppk, cx, cy, sz in cur.execute(f"SELECT Z_PK, ZASSETFORFACE, ZPERSONFORFACE, {cx_col}, {cy_col}, {sz_col} FROM ZDETECTEDFACE WHERE ZASSETFORFACE IS NOT NULL AND ZASSETVISIBLE = 1"):
    u = pk_to_uuid.get(asset_pk)
    if not u: continue
    face_info[fpk] = (u, float(cx or 0.5), float(cy or 0.5), float(sz or 0.35))
    if ppk:
        person_sets[ppk].add(u)
        if ppk not in person_best_face or (sz or 0) > person_best_face[ppk][3]:
            person_best_face[ppk] = (u, float(cx or 0.5), float(cy or 0.5), float(sz or 0.35))
        pname = person_map.get(ppk)
        if pname: uuid_words[u].append(pname)

mem_assets = defaultdict(list)
for apk, mpk in cur.execute("SELECT Z_3CURATEDASSETS, Z_59MEMORIESBEINGCURATEDASSETS FROM Z_3MEMORIESBEINGCURATEDASSETS"):
    u = pk_to_uuid.get(apk)
    if u: mem_assets[mpk].append(u)

memories_list = []
for mpk, title, sub, fav in cur.execute("SELECT Z_PK, ZTITLE, ZSUBTITLE, ZFAVORITE FROM ZMEMORY WHERE ZTITLE IS NOT NULL ORDER BY ZCREATIONDATE DESC"):
    uuids = list(dict.fromkeys(mem_assets.get(mpk, [])))
    if len(uuids) < 2: continue
    clean_t = " ".join(title.replace("\n", " ").split())
    clean_s = " ".join((sub or "").replace("\n", " ").split())
    mid = f"MEMORY_{mpk}"
    memories_list.append({"id": mid, "title": clean_t, "subtitle": clean_s, "count": len(uuids), "favorite": bool(fav), "keyUUID": uuids[0]})
    for u in uuids:
        uuid_words[u].append(clean_t.lower())

corpus = {u: " ".join(arr) for u, arr in uuid_words.items()}

skip_words = {"mand", "kvinde", "voksen", "menneske", "person", "udendørs", "indendørs", "himmel", "natur", "landskab"}
seen_labels = set()
top_cats = []
for sid, uset in sorted(scene_sets.items(), key=lambda x: len(x[1]), reverse=True):
    if len(uset) < 15: break
    w = tax.get(sid, "").split(" ")[0]
    if len(w) < 3 or w in skip_words or w in seen_labels: continue
    seen_labels.add(w)
    top_cats.append({"label": w.capitalize(), "query": w, "count": len(uset)})
    if len(top_cats) >= 24: break

top_ppl = []
person_special_sets = {}
unnamed_idx = 1
pet_idx = 1
for ppk, uset in sorted(person_sets.items(), key=lambda x: len(x[1]), reverse=True):
    if len(uset) < 3: break
    raw = person_map.get(ppk, "")
    is_pet = (person_det_type.get(ppk, 1) in (3, 4))
    if raw:
        disp = " ".join(x.capitalize() for x in raw.split(" "))
    elif is_pet:
        disp = f"Kæledyr #{pet_idx}"
        pet_idx += 1
    else:
        disp = f"Person #{unnamed_idx}"
        unnamed_idx += 1
    pid = f"PERSON_{ppk}"
    person_special_sets[pid] = sorted(uset)
    kf = face_info.get(person_keyface.get(ppk)) or person_best_face.get(ppk)
    kuuid = kf[0] if kf else sorted(uset)[0]
    fx = kf[1] if kf else 0.5
    fy = kf[2] if kf else 0.5
    fsz = kf[3] if kf else 0.35
    top_ppl.append({"id": pid, "name": disp, "query": pid, "count": len(uset), "keyUUID": kuuid, "faceX": fx, "faceY": fy, "faceSize": fsz})
    if len(top_ppl) >= 40: break

receipts, handwriting, illustrations, docs = [], [], [], []
for u, text in corpus.items():
    ws = set(text.split())
    if ws & {"kvittering", "kvitteringer", "receipt", "receipts"}: receipts.append(u)
    if ws & {"håndskrift", "handwriting"}: handwriting.append(u)
    if ws & {"illustration", "illustrationer", "tegning", "drawing", "sketch"}: illustrations.append(u)
    if ws & {"dokument", "dokumenter", "document", "documents"}: docs.append(u)

from itertools import combinations
asset_to_ppks = defaultdict(set)
for ppk, uset in person_sets.items():
    if person_map.get(ppk):
        for u in uset:
            asset_to_ppks[u].add(ppk)

pair_sets = defaultdict(set)
for u, ppks in asset_to_ppks.items():
    if 2 <= len(ppks) <= 5:
        for a, b in combinations(sorted(ppks), 2):
            pair_sets[(a, b)].add(u)

top_groups = []
group_special_sets = {}
for (a, b), uset in sorted(pair_sets.items(), key=lambda x: len(x[1]), reverse=True):
    if len(uset) < 3: break
    na = " ".join(x.capitalize() for x in person_map[a].split())
    nb = " ".join(x.capitalize() for x in person_map[b].split())
    gid = f"GROUP_{a}_{b}"
    group_special_sets[gid] = sorted(uset)
    top_groups.append({"id": gid, "name": f"{na} og {nb}", "count": len(uset), "keyUUID": sorted(uset)[0]})
    if len(top_groups) >= 8: break

payload = {
    "corpus": corpus,
    "topPeople": top_ppl,
    "topGroups": top_groups,
    "topCategories": top_cats,
    "memories": memories_list,
    "specialSets": {
        "RECENTLY_DELETED": trash_uuids,
        "TRASH_PATHS": [str(dst) for x in trash_files for src in [pathlib.Path(x["path"])] for dst in [(home / "ApertureStudio/TrashPreviews" / (x["uuid"] + ".jpg"))] if ((home / "ApertureStudio/TrashPreviews").mkdir(parents=True, exist_ok=True), src.exists() and (__import__("subprocess").run(["sips", "-Z", "400", "-s", "format", "jpeg", str(src), "--out", str(dst)], stdout=-3, stderr=-3), dst.exists())[1])[1]],
        "OTHER_DUPLICATES": dup_uuids,
        "OTHER_TAKEN_BY_ME": taken_by_me,
        "OTHER_IMPORTED": imported_by_me,
        "OTHER_IDS": list(id_doc_uuids),
        "OTHER_RECEIPTS": receipts,
        "OTHER_HANDWRITING": handwriting,
        "OTHER_ILLUSTRATIONS": illustrations,
        "OTHER_DOCS": docs,
        **person_special_sets,
        **group_special_sets,
        **{m["id"]: list(dict.fromkeys(mem_assets[int(m["id"].split("_")[1])])) for m in memories_list}
    }
}
out_path = home / "ApertureStudio/apple_photos_smart_index.json"
out_path.write_text(json.dumps(payload, ensure_ascii=False))
print("SYNCED:", len(corpus), "assets | Trash:", len(trash_uuids), "Dup:", len(dup_uuids), "TakenByMe:", len(taken_by_me), "Imported:", len(imported_by_me), "IDs:", len(id_doc_uuids))
