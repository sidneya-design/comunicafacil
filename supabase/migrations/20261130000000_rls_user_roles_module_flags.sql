-- ========================================================
-- Garante RLS em user_roles e module_flags (revisão 2026-11-30)
-- ========================================================
-- Nenhuma migration deste repo ligava a RLS dessas duas tabelas (foram
-- criadas fora daqui). Sem RLS em user_roles, qualquer pessoa logada podia
-- rodar `update user_roles set role = 'admin'` e virar administradora. Sem
-- RLS em module_flags, qualquer uma ligava/desligava módulos pra todo mundo.
--
-- Não muda nada no uso do app:
--   - o app só lê o PRÓPRIO papel (app.js, select role where user_id = eu),
--     o que a policy "select own role" (20260707000000) já permite;
--   - toda escrita em user_roles é feita pelas Edge Functions com a
--     service_role, que ignora RLS;
--   - is_admin()/is_editor_or_admin()/is_doctor() são security definer e
--     continuam lendo user_roles normalmente;
--   - module_flags continua com leitura livre (só diz quais módulos
--     aparecem, mesmo padrão de game_flags) e o botão de mostrar/esconder
--     módulo, que só aparece pra editor/admin, continua funcionando.
--
-- Pra conferir depois de aplicar (deve voltar vazio):
--   select tablename from pg_tables
--   where schemaname = 'public' and not rowsecurity;

begin;

-- user_roles ---------------------------------------------------------------
alter table public.user_roles enable row level security;

drop policy if exists "select own role" on public.user_roles;
create policy "select own role" on public.user_roles
    for select to authenticated
    using (user_id = auth.uid());
-- Sem policy de insert/update/delete de propósito: só a service_role escreve.

-- module_flags -------------------------------------------------------------
do $$
declare
    pol record;
begin
    if to_regclass('public.module_flags') is not null then
        execute 'alter table public.module_flags enable row level security';

        -- Remove qualquer policy antiga criada fora do repo (nomes desconhecidos,
        -- possivelmente "liberado pra todos") antes de criar as corretas.
        for pol in
            select policyname from pg_policies
            where schemaname = 'public' and tablename = 'module_flags'
        loop
            execute format('drop policy %I on public.module_flags', pol.policyname);
        end loop;

        execute 'create policy "Leitura pública de module_flags" on public.module_flags for select using (true)';
        execute 'create policy "Escrita restrita a editores/admins em module_flags" on public.module_flags for all to authenticated using (public.is_editor_or_admin()) with check (public.is_editor_or_admin())';
    end if;
end $$;

commit;
