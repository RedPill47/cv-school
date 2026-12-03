-- 1. Das Foto bekommt eine eigene Spalte und eine eigene Funktion. So wird es nur
--    hochgeladen, wenn es sich ändert, und nicht bei jedem Speichern mit.
-- 2. admin_export: vollständige Sicherung für das nächtliche Backup (eigenes Geheimnis).

alter table public.dossiers add column if not exists photo text;
update public.dossiers
   set photo = data#>>'{cv,photo}', data = data #- '{cv,photo}'
 where coalesce(data#>>'{cv,photo}', '') <> '';
update public.dossiers set data = data #- '{cv,photo}' where data->'cv' ? 'photo';

create table if not exists public.admin_keys (
  id          serial primary key,
  purpose     text not null,
  key_hash    text not null,
  created_at  timestamptz not null default now()
);
alter table public.admin_keys enable row level security;
revoke all on public.admin_keys from anon, authenticated;

create or replace function public.student_load(p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare r dossiers;
begin
  select * into r from dossiers where code = _norm_code(p_code) and expires_at > now();
  if not found then
    perform pg_sleep(0.5);
    return null;
  end if;
  return json_build_object('code', r.code, 'name', r.name, 'klasse', r.klasse,
                           'data', r.data, 'photo', r.photo, 'rev', r.rev, 'expires_at', r.expires_at,
                           'open', _open_for(r.teacher_id, r.klasse));
end $$;

-- Das Foto steckt nicht in p_data. Ältere Seiten schicken es noch mit: dann wird es
-- von dort in die Foto-Spalte übernommen.
create or replace function public.student_save(p_code text, p_data jsonb, p_rev integer)
returns integer language plpgsql security definer set search_path = public as $$
declare new_rev integer; has_photo boolean := coalesce(p_data->'cv' ? 'photo', false);
begin
  if pg_column_size(p_data) > 600000 then
    raise exception 'Dossier zu groß' using errcode = '54000';
  end if;
  update dossiers set data = p_data #- '{cv,photo}',
                      photo = case when has_photo then nullif(p_data#>>'{cv,photo}', '') else photo end,
                      rev = rev + 1, updated_at = now()
   where code = _norm_code(p_code) and expires_at > now() and rev = p_rev
  returning rev into new_rev;
  if found then return new_rev; end if;
  if exists (select 1 from dossiers where code = _norm_code(p_code) and expires_at > now()) then
    return -1;
  end if;
  return null;
end $$;

-- Foto setzen ('' = entfernen). true wenn gespeichert, null wenn der Code nicht gilt.
create or replace function public.student_photo(p_code text, p_photo text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if p_photo is not null and p_photo <> '' and (length(p_photo) > 400000 or p_photo !~ '^data:image/(jpeg|png|webp);base64,') then
    raise exception 'Ungültiges Foto' using errcode = '22023';
  end if;
  update dossiers set photo = nullif(p_photo, ''), updated_at = now()
   where code = _norm_code(p_code) and expires_at > now();
  if found then return true; end if;
  return null;
end $$;

create or replace function public.teacher_get(p_secret text, p_code text)
returns json language plpgsql security definer set search_path = public as $$
declare tid integer := _teacher_id(p_secret);
begin
  return (select json_build_object('code', d.code, 'name', d.name, 'klasse', d.klasse, 'data', d.data, 'photo', d.photo, 'rev', d.rev)
            from dossiers d where d.code = _norm_code(p_code) and d.teacher_id = tid);
end $$;

-- Alles für die Sicherung. Nur mit dem Backup-Schlüssel (liegt auf dem Backup-Rechner).
create or replace function public.admin_export(p_secret text)
returns json language plpgsql security definer set search_path = public, extensions as $$
begin
  if p_secret is null or p_secret = '' or not exists
     (select 1 from admin_keys where purpose = 'backup' and key_hash = crypt(p_secret, key_hash)) then
    perform pg_sleep(1);
    raise exception 'Kein Zugriff' using errcode = '28P01';
  end if;
  return json_build_object(
    'exported_at', now(),
    'teachers', (select coalesce(json_agg(t order by t.id), '[]') from teachers t),
    'dossiers', (select coalesce(json_agg(d order by d.teacher_id, d.klasse, d.name), '[]') from dossiers d),
    'chapter_locks', (select coalesce(json_agg(c), '[]') from chapter_locks c));
end $$;

revoke execute on function public.student_photo(text, text), public.admin_export(text) from public, anon, authenticated;
grant execute on function public.student_photo(text, text), public.admin_export(text) to anon, authenticated;
