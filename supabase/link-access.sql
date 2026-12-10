begin;
create table if not exists book_private.link_access (id integer primary key check (id=1),token_hash text not null check(token_hash ~ '^[a-f0-9]{64}$'));
alter table book_private.link_access enable row level security;
revoke all on book_private.link_access from public, anon, authenticated;
create or replace function public.book_get_link(access_token text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb;
begin
  if access_token is null or access_token !~ '^[a-f0-9]{64}$' or not exists(select 1 from book_private.link_access where id=1 and token_hash=encode(sha256(convert_to(access_token,'UTF8')),'hex')) then
    raise exception '승인된 팀 계정만 접근할 수 있습니다.' using errcode='42501';
  end if;
  select jsonb_build_object('budget',budget,'names',names,'books',books,'rev',rev)
  into result from book_private.team where id=1;
  if result is null then raise exception '관리자가 예산을 초기화해야 합니다.'; end if;
  return result;
end; $$;

create or replace function public.book_change_link(access_token text,action text,payload jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare t book_private.team%rowtype;
  p integer; price integer; name text; title text; author text; publisher text; url text; item_id text; item jsonb; idx integer;
  used bigint;
begin
  if access_token is null or access_token !~ '^[a-f0-9]{64}$' or not exists(select 1 from book_private.link_access where id=1 and token_hash=encode(sha256(convert_to(access_token,'UTF8')),'hex')) then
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
      title:=btrim(payload->>'title'); author:=coalesce(btrim(payload->>'author'),''); publisher:=coalesce(btrim(payload->>'publisher'),''); url:=payload->>'url';
      if p is null or p not between 0 and 5 or price is null or price<1 or title is null or length(title) not between 1 and 250 or length(author)>250 or length(publisher)>250 or url is null or length(url)>2048 or url !~ '^https?://[^/?#[:space:]@]+([/?#]|$)' then raise exception '신청 정보를 확인하세요.'; end if;
      item:=jsonb_build_object('id',coalesce(item_id,gen_random_uuid()::text),'person',p,'price',price,'title',title,'author',author,'publisher',publisher,'url',url);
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

revoke all on function public.book_get_link(text) from public, anon, authenticated;
revoke all on function public.book_change_link(text,text,jsonb) from public, anon, authenticated;
grant execute on function public.book_get_link(text) to anon, authenticated;
grant execute on function public.book_change_link(text,text,jsonb) to anon, authenticated;
commit;
-- Initialize the team and private link separately. Do not commit the link key.
