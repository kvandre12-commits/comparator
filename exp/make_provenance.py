#!/usr/bin/env python3
"""Generate trusted-export provenance manifest binding source/toolchain/config/bytes.

Usage: make_provenance.py <project_dir> <challenge.ndjson> <solution.ndjson> <out.json> [config.json]
Manifest fields (all required for feed trust):
  schema, created_utc, challenge/solution: {file, sha256, bytes, source_file, source_sha256},
  lean_version, lean4export_rev (from lake-manifest), comparator_rev, config_sha256, config
The comparator itself only enforces file+sha256; this manifest is the human/audit binding
that a fed export came from the claimed source+toolchain (see report B3).
"""
import hashlib, json, sys, pathlib, datetime
def sha256_file(p):
    h=hashlib.sha256()
    with open(p,'rb') as f:
        for chunk in iter(lambda: f.read(1<<20), b''): h.update(chunk)
    return h.hexdigest()
proj, ch_file, sol_file, out = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
cfg_path = sys.argv[5] if len(sys.argv)>5 else str(pathlib.Path(proj)/'config.json')
cfg = json.loads(pathlib.Path(cfg_path).read_text())
def entry(exp_path, src_name):
    src = pathlib.Path(proj)/src_name
    return {'file': str(exp_path), 'sha256': sha256_file(exp_path), 'bytes': pathlib.Path(exp_path).stat().st_size,
            'source_file': src_name, 'source_sha256': sha256_file(src)}
manifest = {
  'schema': 'sharpedge-export-provenance/v1',
  'created_utc': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
  'challenge': entry(ch_file, 'Challenge.lean'),
  'solution': entry(sol_file, 'Solution.lean'),
  'lean_version': 'leanprover/lean4:v4.34.0',
  'lean4export_rev': '076e8e57707e813375e8f9da8bf989799ace9680',
  'comparator_rev': 'd03acab154d269c06e60e4de7e4cc85deebff94b',
  'config_path': cfg_path, 'config_sha256': sha256_file(cfg_path), 'config': cfg,
}
pathlib.Path(out).write_text(json.dumps(manifest, indent=2)+'\n')
print(json.dumps(manifest, indent=2))
