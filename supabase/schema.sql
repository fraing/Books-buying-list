-- Run in the SQL Editor of your dedicated Supabase project.
-- No company-specific budget or names are committed to this public repository.
begin;
create schema if not exists book_private;
revoke all on schema book_private from public, anon, authenticated;
create table if not exists book_private.team (
  id integer primary key check(id=1),
  budget integer not null check(budget>0),
  names jsonb not null check(jsonb_typeof(names)='array' and jsonb_array_length(names)=6),
  books jsonb not null default '[]'::jsonb check(jsonb_typeof(books)='array'),
  rev bigint not null default 0
);
create table if not exists book_private.members (uid uuid primary key references auth.users(id) on delete cascade);
alter table book_private.team enable row level security;
alter table book_private.members enable row level security;
revoke all on all tables in schema book_private from public, anon, authenticated;

create or replace function public.book_get() returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if auth.uid() is null or not exists(select 1 from book_private.members where uid=auth.uid()) then
    raise exception '승인된 팀 계정만 접근할 수 있습니다.' using errcode='42501';
  end if;
  select jsonb_build_object('budget',budget,'names',names,'books',books,'rev',rev)
  into result from book_private.team where id=1;
  if result is null then raise exception '관리자가 예산을 초기화해야 합니다.'; end if;
  return result;
end; $$;

create or replace function public.book_change(action text,payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare t book_private.team%rowtype;
  p integer; price integer; name text; title text; url text; item_id text; item jsonb; idx integer;
  used bigint;
begin
  if auth.uid() is null or not exists(select 1 from book_private.members where uid=auth.uid()) then
    raise exception '승인된 팀 계정만 접근할 수 있습니다.' using errcode='42501';
  end if;
  select * into t from book_private.team where id=1 for update;
  if not found then raise exception '관리자가 예산을 초기화해야 합니다.'; end if;
  if action='rename' then
    p := (payload->>'person')::integer; name:=btrim(payload->>'name');
    if p is null or p not between 0 and 5 or name is null or length(name) not between 1 and 25 then raise exception '신청자 이름을 확인하세요.'; end if;
    t.names := jsonb_set(t.names,array[p::text],to_jsonb(name),false);
  elsif action in ('save','delete') then
    item_id:=payload->>'id';
    if item_id is not null then
      select (ord-1)::integer into idx from jsonb_array_elements(t.books) with ordinality as x(b,ord) where b->>'id'=item_id;
      if not found then raise exception '이미 변경 또는 삭제된 신청입니다. 목록을 갱신하세요.'; end if;
    end if;
    if action='delete' then
      if item_id is null then raise exception '삭제할 신청이 없습니다.'; end if;
      t.books:=t.books-idx;
    else
      p := (payload->>'person')::integer; price:=(payload->>'price')::integer;
      title:=btrim(payload->>'title'); url:=payload->>'url';
      if p is null or p not between 0 and 5 or price is null or price<1 or title is null or length(title) not between 1 and 250 or url is null or length(url)>2048 or url !~ '^https?://[^/?#[:space:]@]+([/?#]|$)' then raise exception '신청 정보를 확인하세요.'; end if;
      item:=jsonb_build_object('id',coalesce(item_id,gen_random_uuid()::text),'person',p,'price',price,'title',title,'url',url);
      if item_id is null then t.books:=t.books||jsonb_build_array(item);
      else t.books:=jsonb_set(t.books,array[idx::text],item,false); end if;
    end if;
  else raise exception '알 수 없는 요청입니다.';
  end if;
  select coalesce(sum((b->>'price')::bigint),0) into used from jsonb_array_elements(t.books) as x(b);
  if used>t.budget then raise exception '잔여 예산을 초과합니다.'; end if;
  update book_private.team set names=t.names,books=t.books,rev=t.rev+1 where id=1 returning * into t;
  return jsonb_build_object('budget',t.budget,'names',t.names,'books',t.books,'rev',t.rev);
end; $$;
revoke all on function public.book_get() from public, anon, authenticated;
revoke all on function public.book_change(text,jsonb) from public, anon, authenticated;
grant execute on function public.book_get() to authenticated;
grant execute on function public.book_change(text,jsonb) to authenticated;
commit;
-- Initialize a single budget row and approved member(s) separately in the SQL Editor.
