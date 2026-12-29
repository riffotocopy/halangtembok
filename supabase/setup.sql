-- Balapan Tembok: profil, XP, poin (aman: pemain tidak bisa menulis angka sendiri)
-- Tempel seluruh isi berkas ini di Supabase > SQL Editor, lalu tekan Run. Aman dijalankan ulang.

create table if not exists public.profiles(
  id uuid primary key references auth.users(id) on delete cascade,
  name text not null default '' check (char_length(name) <= 12),
  avatar int not null default 0 check (avatar between 0 and 99),
  unlocked int[] not null default '{}',
  xp int not null default 0 check (xp >= 0),
  pts int not null default 1000 check (pts >= 100),
  games int not null default 0,
  wins int not null default 0,
  losses int not null default 0,
  streak int not null default 0,
  best_streak int not null default 0,
  online_games int not null default 0,
  online_wins int not null default 0,
  day date not null default current_date,
  day_xp_bot int not null default 0,
  day_xp_human int not null default 0,
  day_human_games int not null default 0,
  created_at timestamptz not null default now()
);

create table if not exists public.game_reports(
  game_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  seat int not null,
  winner int not null,
  forfeit boolean not null default false,
  applied boolean not null default false,
  created_at timestamptz not null default now(),
  primary key (game_id, user_id)
);

alter table public.profiles enable row level security;
alter table public.game_reports enable row level security;

drop policy if exists "profil sendiri" on public.profiles;
create policy "profil sendiri" on public.profiles
  for select to authenticated using (id = (select auth.uid()));
-- Sengaja tidak ada policy insert/update/delete: semua perubahan lewat fungsi di bawah.

revoke all on public.profiles from anon, authenticated;
revoke all on public.game_reports from anon, authenticated;
grant select on public.profiles to authenticated;

-- profil dibuat otomatis saat akun baru terdaftar
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles(id) values (new.id) on conflict do nothing;
  return new;
end $$;
revoke execute on function public.handle_new_user() from public, anon, authenticated;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
  for each row execute function public.handle_new_user();

-- akun yang sudah ada sebelum skrip ini dijalankan
insert into public.profiles(id) select id from auth.users on conflict do nothing;

-- ganti nama dan karakter (karakter gratis 0-3, lainnya harus sudah terbuka)
create or replace function public.set_profile(p_name text, p_avatar int) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); clean text;
begin
  if uid is null then raise exception 'belum masuk'; end if;
  clean := left(btrim(regexp_replace(coalesce(p_name,''), '[<>&"''`[:cntrl:]]', '', 'g')), 12);
  update public.profiles set name = clean,
    avatar = case when p_avatar between 0 and 3 or p_avatar = any(unlocked) then p_avatar else avatar end
  where id = uid;
end $$;

-- terapkan hasil satu game ke satu pemain (hanya dipanggil dari fungsi lain)
create or replace function public.apply_result(p_user uuid, p_won boolean, p_human boolean, p_forfeit boolean) returns void
language plpgsql security definer set search_path = public as $$
declare p public.profiles; gain int; room int;
begin
  select * into p from public.profiles where id = p_user for update;
  if not found then return; end if;
  if p.day <> current_date then
    p.day := current_date; p.day_xp_bot := 0; p.day_xp_human := 0; p.day_human_games := 0;
  end if;
  if p_human then
    if p.day_human_games >= 20 then
      update public.profiles set day = p.day, day_xp_bot = p.day_xp_bot,
        day_xp_human = p.day_xp_human, day_human_games = p.day_human_games where id = p_user;
      return;
    end if;
    gain := case when p_forfeit then 10 else 10 + case when p_won then 25 else 0 end end;
    room := greatest(0, 500 - p.day_xp_human); gain := least(gain, room);
    p.day_xp_human := p.day_xp_human + gain; p.day_human_games := p.day_human_games + 1;
    if not p_forfeit then
      p.pts := greatest(100, p.pts + case when p_won then 25 else -15 end);
    end if;
    p.online_games := p.online_games + 1;
    if p_won then p.online_wins := p.online_wins + 1; end if;
  else
    gain := 10 + case when p_won then 15 else 0 end;
    room := greatest(0, 150 - p.day_xp_bot); gain := least(gain, room);
    p.day_xp_bot := p.day_xp_bot + gain;
  end if;
  p.xp := p.xp + gain;
  p.games := p.games + 1;
  if p_won then
    p.wins := p.wins + 1; p.streak := p.streak + 1; p.best_streak := greatest(p.best_streak, p.streak);
  else
    p.losses := p.losses + 1; p.streak := 0;
  end if;
  update public.profiles set xp = p.xp, pts = p.pts, games = p.games, wins = p.wins, losses = p.losses,
    streak = p.streak, best_streak = p.best_streak, online_games = p.online_games, online_wins = p.online_wins,
    day = p.day, day_xp_bot = p.day_xp_bot, day_xp_human = p.day_xp_human, day_human_games = p.day_human_games
  where id = p_user;
end $$;
revoke execute on function public.apply_result(uuid, boolean, boolean, boolean) from public, anon, authenticated;

-- lapor hasil game selesai
--  p_humans = 1  : lawan bot (XP kecil, ada batas harian)
--  p_humans >= 2 : lawan manusia; baru dihitung setelah pemain lain melaporkan pemenang yang sama
--  p_forfeit     : lawan keluar; hanya XP kecil, tanpa poin
create or replace function public.report_result(p_game text, p_seat int, p_winner int, p_humans int, p_forfeit boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); n int; other uuid; fresh boolean;
begin
  if uid is null then raise exception 'belum masuk'; end if;
  if p_game is null or char_length(p_game) not between 8 and 40 then raise exception 'id game salah'; end if;
  if p_seat not between 0 and 5 or p_winner not between 0 and 5 or p_humans not between 1 and 6 then
    return;  -- seri atau data tidak masuk akal: abaikan
  end if;
  insert into public.game_reports(game_id, user_id, seat, winner, forfeit)
    values (p_game, uid, p_seat, p_winner, coalesce(p_forfeit,false)) on conflict do nothing;
  get diagnostics n = row_count;
  if n = 0 then return; end if;       -- sudah pernah dilaporkan

  if p_humans = 1 then
    update public.game_reports set applied = true where game_id = p_game and user_id = uid;
    perform public.apply_result(uid, p_winner = p_seat, false, false);
  elsif coalesce(p_forfeit,false) then
    if p_winner = p_seat then
      update public.game_reports set applied = true where game_id = p_game and user_id = uid;
      perform public.apply_result(uid, true, true, true);
    end if;
  else
    select user_id into other from public.game_reports
      where game_id = p_game and user_id <> uid and winner = p_winner and seat <> p_seat
        and not forfeit and seat between 0 and 5 limit 1;
    if other is not null then
      update public.game_reports set applied = true
        where game_id = p_game and user_id = uid and not applied returning true into fresh;
      if fresh then perform public.apply_result(uid, p_winner = p_seat, true, false); end if;
      fresh := null;
      update public.game_reports set applied = true
        where game_id = p_game and user_id = other and not applied returning true into fresh;
      if fresh then
        perform public.apply_result(other, p_winner = (select seat from public.game_reports where game_id = p_game and user_id = other), true, false);
      end if;
    end if;
  end if;
end $$;

-- keluar di tengah game: poin berkurang, tanpa XP
create or replace function public.report_quit(p_game text) returns void
language plpgsql security definer set search_path = public as $$
declare uid uuid := auth.uid(); n int;
begin
  if uid is null then raise exception 'belum masuk'; end if;
  if p_game is null or char_length(p_game) not between 8 and 40 then raise exception 'id game salah'; end if;
  insert into public.game_reports(game_id, user_id, seat, winner, forfeit, applied)
    values (p_game, uid, 0, -2, false, true) on conflict do nothing;
  get diagnostics n = row_count;
  if n = 0 then return; end if;
  update public.profiles set pts = greatest(100, pts - 15), games = games + 1, losses = losses + 1,
    streak = 0, online_games = online_games + 1 where id = uid;
end $$;

revoke execute on function public.set_profile(text, int) from public, anon;
revoke execute on function public.report_result(text, int, int, int, boolean) from public, anon;
revoke execute on function public.report_quit(text) from public, anon;
grant execute on function public.set_profile(text, int) to authenticated;
grant execute on function public.report_result(text, int, int, int, boolean) to authenticated;
grant execute on function public.report_quit(text) to authenticated;
