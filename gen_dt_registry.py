import pathlib, re, json

iop_dir = pathlib.Path.home() / "Downloads/darktable-release-5.8.0/src/iop"
modules = []

for cfile in sorted(iop_dir.glob("*.c")):
    mod = cfile.stem
    txt = cfile.read_text(errors="ignore")
    ver_m = re.search(r"DT_MODULE_INTROSPECTION\s*\(\s*(\d+)", txt)
    if not ver_m:
        continue
    ver = int(ver_m.group(1))
    struct_m = re.search(r"typedef\s+struct\s+dt_iop_" + re.escape(mod) + r"_params_t\s*\{(.*?)\}\s*dt_iop_" + re.escape(mod) + r"_params_t;", txt, re.S)
    if not struct_m:
        struct_m = re.search(r"typedef\s+struct\s+dt_iop_\w+_params_t\s*\{(.*?)\}\s*dt_iop_\w+_params_t;", txt, re.S)
    if not struct_m:
        continue
    fields = []
    for raw_line in struct_m.group(1).splitlines():
        line = raw_line.strip()
        if not line or line.startswith("//") or line.startswith("/*"):
            continue
        m_f = re.match(r"^(float|int|int32_t|uint32_t|gboolean)\s+([a-zA-Z0-9_]+)\s*;(.*)$", line)
        if not m_f:
            continue
        ctype, fname, comment = m_f.groups()
        mn = re.search(r"\$MIN:\s*([-+]?\d+(?:\.\d+)?)", comment)
        mx = re.search(r"\$MAX:\s*([-+]?\d+(?:\.\d+)?)", comment)
        df = re.search(r"\$DEFAULT:\s*([-+]?\d+(?:\.\d+)?|TRUE|FALSE)", comment)
        ds = re.search(r'\$DESCRIPTION:\s*"([^"]+)"', comment)
        dval = 0.0
        if df:
            raw_d = df.group(1)
            dval = 1.0 if raw_d == "TRUE" else (0.0 if raw_d == "FALSE" else float(raw_d))
        fields.append({
            "name": fname,
            "ctype": ctype,
            "min": float(mn.group(1)) if mn else -1.0,
            "max": float(mx.group(1)) if mx else 1.0,
            "default": dval,
            "label": ds.group(1) if ds else fname.replace("_", " "),
            "hasRange": bool(mn and mx and ctype == "float")
        })
    if fields:
        modules.append({"id": mod, "version": ver, "fields": fields})

out_json = pathlib.Path("/Volumes/Master Foto Drive/Photo Commander/dt_iop_schema.json")
out_json.write_text(json.dumps(modules, indent=2))
print(f"Extracted {len(modules)} darktable modules with exact C structs to {out_json}")
