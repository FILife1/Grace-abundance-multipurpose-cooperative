-- Grace Abundance Member Portal: database setup. Run once in Supabase: SQL Editor > New query > paste > Run.
create type app_role as enum ('member','chairman','vice_chairman','secretary_general','treasurer','financial_secretary','loan_committee','supervisory');

create table profiles(
 id uuid primary key references auth.users on delete cascade,
 full_name text, phone text,
 role app_role not null default 'member',
 status text not null default 'pending' check (status in ('pending','active','deactivated')),
 tenure_end date, deactivated_reason text,
 consent_version text, consent_at timestamptz,
 created_at timestamptz default now());

create table ledger(
 id bigserial primary key,
 member_id uuid not null references profiles(id),
 kind text not null check (kind in ('savings','shares','voluntary','fee','loan_disbursed','loan_repaid','withdrawal','dividend')),
 amount numeric(14,2) not null check (amount>0),
 receipt_no text, note text,
 created_by uuid references profiles(id) default auth.uid(),
 created_at timestamptz default now());

create table requests(
 id bigserial primary key,
 type text not null check (type in ('loan','membership','withdrawal','welfare')),
 member_id uuid not null references profiles(id) default auth.uid(),
 payload jsonb not null default '{}',
 stage int not null default 0,
 status text not null default 'open' check (status in ('open','approved','rejected')),
 created_at timestamptz default now());

create table approvals(
 id bigserial primary key,
 request_id bigint references requests(id) on delete cascade,
 officer_id uuid references profiles(id),
 role app_role, decision text check (decision in ('approved','rejected')), reason text,
 signed_at timestamptz default now());

create table audit_log(id bigserial primary key, actor uuid, action text, detail jsonb, at timestamptz default now());

create function handle_new_user() returns trigger language plpgsql security definer set search_path=public as $$
begin
 insert into profiles(id,full_name,phone,consent_version,consent_at)
 values(new.id,new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'phone',new.raw_user_meta_data->>'consent_v',nullif(new.raw_user_meta_data->>'consent_at','')::timestamptz);
 return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function handle_new_user();

create function my_role() returns app_role language sql stable security definer set search_path=public as $$
 select role from profiles where id=auth.uid() and status='active' $$;
create function is_officer() returns boolean language sql stable security definer set search_path=public as $$
 select coalesce(my_role() in ('chairman','vice_chairman','secretary_general','treasurer','financial_secretary','loan_committee','supervisory'),false) $$;
create function stage_role(t text,s int) returns app_role language sql immutable as $$
 select (case when t='loan' then (array['loan_committee','chairman','treasurer'])[s+1] else (array['secretary_general','chairman','treasurer'])[s+1] end)::app_role $$;

alter table profiles enable row level security; alter table ledger enable row level security; alter table requests enable row level security; alter table approvals enable row level security; alter table audit_log enable row level security;
create policy p_sel on profiles for select using (id=auth.uid() or is_officer());
create policy l_sel on ledger for select using (member_id=auth.uid() or is_officer());
create policy l_ins on ledger for insert with check (my_role() in ('treasurer','financial_secretary'));
create policy r_sel on requests for select using (member_id=auth.uid() or is_officer());
create policy a_sel on approvals for select using (is_officer() or exists(select 1 from requests r where r.id=request_id and r.member_id=auth.uid()));
create policy g_sel on audit_log for select using (my_role() in ('chairman','vice_chairman','supervisory'));

create function submit_loan(p_amount numeric,p_months int) returns bigint language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); sav numeric; outl numeric; firstdep timestamptz; cat text; minsav numeric; maxm int; intr numeric; rid bigint;
begin
 if not exists(select 1 from profiles where id=uid and status='active') then raise exception 'Your account is not active'; end if;
 if p_amount<=0 or p_months<=0 then raise exception 'Enter a valid amount and period'; end if;
 select coalesce(sum(case when kind in('savings','voluntary','dividend') then amount when kind='withdrawal' then -amount else 0 end),0),
        coalesce(sum(case when kind='loan_disbursed' then amount when kind='loan_repaid' then -amount else 0 end),0),
        min(case when kind='savings' then created_at end)
 into sav,outl,firstdep from ledger where member_id=uid;
 if p_amount<=600000 then cat:='small';minsav:=100000;maxm:=6;
 elsif p_amount<=2000000 then cat:='medium';minsav:=500000;maxm:=12;
 else cat:='large';minsav:=1000000;maxm:=24; end if;
 if firstdep is null or firstdep>now()-interval '1 year' then raise exception 'You must be a constant contributor for at least 1 year'; end if;
 if sav<minsav then raise exception 'Minimum savings for a % loan is %',cat,minsav; end if;
 if p_months>maxm then raise exception 'Maximum repayment for a % loan is % months',cat,maxm; end if;
 if outl+p_amount>2*sav then raise exception 'Total loans cannot exceed 2 times your savings'; end if;
 intr:=p_amount*0.20*p_months/12;
 insert into requests(type,member_id,payload) values('loan',uid,jsonb_build_object('amount',p_amount,'months',p_months,'category',cat,'interest',intr,'total',p_amount+intr,'instalment',round((p_amount+intr)/p_months))) returning id into rid;
 insert into audit_log(actor,action,detail) values(uid,'loan_submitted',jsonb_build_object('request',rid));
 return rid;
end $$;

create function submit_request(p_type text,p_payload jsonb) returns bigint language plpgsql security definer set search_path=public as $$
declare rid bigint;
begin
 if p_type not in('membership','withdrawal','welfare') then raise exception 'Unknown request type'; end if;
 if not exists(select 1 from profiles where id=auth.uid() and status='active') then raise exception 'Your account is not active'; end if;
 insert into requests(type,member_id,payload) values(p_type,auth.uid(),coalesce(p_payload,'{}')) returning id into rid;
 insert into audit_log(actor,action,detail) values(auth.uid(),p_type||'_submitted',jsonb_build_object('request',rid));
 return rid;
end $$;

create function decide_request(p_id bigint,p_decision text,p_reason text default null) returns void language plpgsql security definer set search_path=public as $$
declare r requests%rowtype; me app_role:=my_role(); need app_role;
begin
 if me is null then raise exception 'Not allowed'; end if;
 select * into r from requests where id=p_id for update;
 if not found or r.status<>'open' then raise exception 'Request is not open'; end if;
 if r.member_id=auth.uid() then raise exception 'You cannot approve your own request'; end if;
 need:=stage_role(r.type,r.stage);
 if not (me=need or (need='chairman' and me='vice_chairman')) then raise exception 'It is the % step',need; end if;
 if p_decision not in('approved','rejected') then raise exception 'Invalid decision'; end if;
 insert into approvals(request_id,officer_id,role,decision,reason) values(p_id,auth.uid(),me,p_decision,p_reason);
 if p_decision='rejected' then update requests set status='rejected' where id=p_id;
 elsif r.stage>=2 then update requests set status='approved',stage=3 where id=p_id;
 else update requests set stage=r.stage+1 where id=p_id; end if;
 insert into audit_log(actor,action,detail) values(auth.uid(),'request_'||p_decision,jsonb_build_object('request',p_id,'role',me));
end $$;

-- Chairman or Vice Chairman only: admit a member, change office, or deactivate. Not on yourself; the Chairman only by the Vice Chairman and the reverse.
create function admin_set_profile(p_id uuid,p_role app_role,p_status text,p_reason text default null) returns void language plpgsql security definer set search_path=public as $$
declare me app_role:=my_role(); t profiles%rowtype;
begin
 if me not in('chairman','vice_chairman') then raise exception 'Only the Chairman or Vice Chairman can do this'; end if;
 select * into t from profiles where id=p_id;
 if not found then raise exception 'Person not found'; end if;
 if p_id=auth.uid() then raise exception 'You cannot change your own account'; end if;
 if (t.role='chairman' and me<>'vice_chairman') or (t.role='vice_chairman' and me<>'chairman') then raise exception 'Only the other of the two can confirm this'; end if;
 if p_status not in('pending','active','deactivated') then raise exception 'Invalid status'; end if;
 update profiles set role=p_role,status=p_status,deactivated_reason=case when p_status='deactivated' then p_reason else null end where id=p_id;
 insert into audit_log(actor,action,detail) values(auth.uid(),'profile_changed',jsonb_build_object('target',p_id,'role',p_role,'status',p_status,'reason',p_reason));
end $$;

revoke execute on function submit_loan,submit_request,decide_request,admin_set_profile from public, anon;
grant execute on function submit_loan,submit_request,decide_request,admin_set_profile to authenticated;
