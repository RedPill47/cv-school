#!/usr/bin/env python3
"""Turn a nightly backup into SQL that puts dossiers back.

    restore.py BACKUP.json.gz --code ABCD-EFGH    one student
    restore.py BACKUP.json.gz --teacher 1         all students + chapter settings of one teacher account
    restore.py BACKUP.json.gz --all               everything, teacher accounts included

Prints SQL; run it in the Supabase SQL editor (project cv-school).
Existing dossiers with the same code are overwritten with the backed-up content;
others are left alone. A student who has the page open gets the
"changed on another computer" question and should load the other version.
"""
import argparse, gzip, json, re, secrets, sys

ap = argparse.ArgumentParser()
ap.add_argument("backup")
g = ap.add_mutually_exclusive_group(required=True)
g.add_argument("--code")
g.add_argument("--teacher", type=int)
g.add_argument("--all", action="store_true")
a = ap.parse_args()

with gzip.open(a.backup, "rt", encoding="utf-8") as f:
    d = json.load(f)

if a.code:
    code = re.sub(r"[^A-Za-z0-9]", "", a.code).upper()
    dossiers = [x for x in d["dossiers"] if x["code"] == code]
    locks, teachers = [], []
elif a.teacher is not None:
    dossiers = [x for x in d["dossiers"] if x["teacher_id"] == a.teacher]
    locks = [x for x in d["chapter_locks"] if x["teacher_id"] == a.teacher]
    teachers = []
else:
    dossiers, locks, teachers = d["dossiers"], d["chapter_locks"], d["teachers"]
if not dossiers and not teachers:
    sys.exit("Nothing matches in this backup.")

def lit(obj):
    s = json.dumps(obj, ensure_ascii=False)
    tag = "j" + secrets.token_hex(4)
    while "$" + tag + "$" in s:
        tag = "j" + secrets.token_hex(4)
    return f"${tag}${s}${tag}$::jsonb"

out = [f"-- restore from backup of {d['exported_at']}: {len(dossiers)} dossiers", "begin;"]
if teachers:
    out.append(f"""insert into public.teachers select * from jsonb_populate_recordset(null::public.teachers, {lit(teachers)})
  on conflict (id) do update set name = excluded.name, pw_hash = excluded.pw_hash;
select setval(pg_get_serial_sequence('public.teachers', 'id'), (select max(id) from public.teachers));""")
if dossiers:
    out.append(f"""insert into public.dossiers select * from jsonb_populate_recordset(null::public.dossiers, {lit(dossiers)})
  on conflict (code) do update set teacher_id = excluded.teacher_id, name = excluded.name, klasse = excluded.klasse,
    data = excluded.data, photo = excluded.photo, rev = greatest(public.dossiers.rev, excluded.rev) + 1,
    updated_at = now(), expires_at = greatest(public.dossiers.expires_at, excluded.expires_at, now() + interval '7 days');""")
if locks:
    out.append(f"""insert into public.chapter_locks select * from jsonb_populate_recordset(null::public.chapter_locks, {lit(locks)})
  on conflict (teacher_id, klasse) do update set open_chapters = excluded.open_chapters, updated_at = now();""")
out.append("commit;")
print("\n".join(out))
