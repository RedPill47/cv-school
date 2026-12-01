-- 1. Das CV-Foto wird jetzt mit dem Dossier gespeichert (vorher nur im Browser).
-- 2. Die Lehrerin kann den Zugang bis zu einem Datum verlängern (bis 1 Jahr),
--    für alle ihre Schüler oder eine Klasse.

create or replace function public.student_save(p_code text, p_data jsonb, p_rev integer)
returns integer language plpgsql security definer set search_path = public as $$
declare new_rev integer;
begin
  if pg_column_size(p_data) > 600000 then
    raise exception 'Dossier zu groß' using errcode = '54000';
  end if;
  update dossiers set data = p_data, rev = rev + 1, updated_at = now()
   where code = _norm_code(p_code) and expires_at > now() and rev = p_rev
  returning rev into new_rev;
  if found then return new_rev; end if;
  if exists (select 1 from dossiers where code = _norm_code(p_code) and expires_at > now()) then
    return -1;
  end if;
  return null;
end $$;

create or replace function public.teacher_create(p_secret text, p_names text[], p_klasse text default '', p_days integer default 35)
returns table(code text, name text) language plpgsql security definer set search_path = public as $$
declare tid integer := _teacher_id(p_secret); n text;
begin
  foreach n in array p_names loop
    n := btrim(n);
    continue when n = '';
    code := _new_code(); name := n;
    insert into dossiers(code, teacher_id, name, klasse, expires_at)
      values (code, tid, name, coalesce(btrim(p_klasse), ''), now() + make_interval(days => greatest(1, least(p_days, 366))));
    return next;
  end loop;
end $$;

-- Zugang bis einschließlich p_until (Ortszeit Luxemburg). p_klasse = null: alle Klassen.
create or replace function public.teacher_set_expiry(p_secret text, p_klasse text, p_until date)
returns integer language plpgsql security definer set search_path = public as $$
declare tid integer := _teacher_id(p_secret); n integer;
begin
  if p_until is null or p_until < current_date or p_until > current_date + 366 then
    raise exception 'Datum muss zwischen heute und in einem Jahr liegen' using errcode = '22023';
  end if;
  update dossiers set expires_at = (p_until + time '23:59') at time zone 'Europe/Luxembourg'
   where teacher_id = tid and (p_klasse is null or klasse = btrim(p_klasse));
  get diagnostics n = row_count; return n;
end $$;

revoke execute on function public.teacher_set_expiry(text, text, date) from public, anon, authenticated;
grant execute on function public.teacher_set_expiry(text, text, date) to anon, authenticated;
