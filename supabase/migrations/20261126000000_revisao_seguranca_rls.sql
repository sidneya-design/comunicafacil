-- ========================================================
-- Revisão de segurança (2026-11-25): fecha brechas de RLS
-- ========================================================
-- ANTES DE APLICAR, rode a consulta abaixo. Ela lista quem está vinculado a
-- uma empresa SEM ser médico — essas pessoas perdem o acesso aos dados da
-- empresa com esta migração (é a correção). Se aparecer alguém que trabalha
-- como médico, corrija o papel dele para 'doctor' antes.
--
--   select u.email, r.role, m.company_id
--   from public.company_members m
--   join auth.users u on u.id = m.user_id
--   left join public.user_roles r on r.user_id = m.user_id
--   where coalesce(r.role, 'viewer') <> 'doctor';
--
-- O que muda:
--   1. user_company_id() só devolve a empresa de quem é MÉDICO. Antes,
--      qualquer pessoa em company_members (viewer, paciente vinculado) era
--      tratada como médico da empresa: lia todos os pacientes, resultados,
--      lembretes e uso, e escrevia no banco da empresa e nos exercícios dos
--      pacientes (via is_doctor_of_patient e as ~45 policies que usam isso).
--   2. "Próprio banco" (exercises/topics/virtues/audio_clips): passa a exigir
--      papel médico, e o company_id/patient_id gravados têm de ser os dele.
--      Antes qualquer logado gravava com doctor_user_id = ele mesmo e
--      patient_id/company_id de QUALQUER paciente/empresa — o conteúdo
--      aparecia pra esse paciente/empresa.
--   3. "Modificação isolada por perfil" (exercises/medias/books): quem não é
--      editor/admin precisa ser médico, e não pode mais criar linha com
--      doctor_user_id E patient_id nulos (formato do conteúdo GLOBAL do
--      admin, que aparece para todos os médicos de todas as empresas).
--   4. Storage:
--      - bucket books: leitura só do arquivo/capa de um livro que a pessoa
--        pode ver (a própria RLS de books filtra). Antes qualquer logado lia
--        qualquer arquivo, inclusive livros privados de outras empresas.
--      - books e media_uploads: alterar/apagar arquivo só admin/editor ou o
--        médico que enviou. Antes qualquer médico apagava arquivos de outras
--        empresas.
--
-- O que NÃO muda (conferido no app.js/book-reader.js):
--   - médico continua criando/editando no próprio banco, no da empresa e nos
--     pacientes dele; o app sempre manda doctor_user_id ou patient_id;
--   - admin/editor seguem com acesso total (is_editor_or_admin);
--   - paciente continua abrindo livros liberados (URL assinada) e vendo os
--     próprios dados (current_patient_id);
--   - o app nunca altera/apaga arquivo de media_uploads.
-- Única diferença visível: se um médico apaga um livro do banco da empresa
-- que foi enviado por um COLEGA, a linha some normalmente, mas o arquivo
-- fica no storage (o app só registra um aviso no console).

begin;

-- 1. Empresa só para médico ---------------------------------------------
create or replace function public.user_company_id()
returns uuid language sql stable security definer set search_path = public
as $$
    select cm.company_id
    from public.company_members cm
    join public.user_roles ur on ur.user_id = cm.user_id and ur.role = 'doctor'
    where cm.user_id = auth.uid();
$$;

-- 2. "Próprio banco" --------------------------------------------------------
drop policy if exists "Escrita de médicos em exercises do próprio banco" on public.exercises;
create policy "Escrita de médicos em exercises do próprio banco" on public.exercises
    for all to authenticated
    using (doctor_user_id is not null and doctor_user_id = auth.uid())
    with check (
        doctor_user_id is not null and doctor_user_id = auth.uid()
        and public.is_doctor()
        and (company_id is null or company_id = public.user_company_id())
        and (patient_id is null or public.is_doctor_of_patient(patient_id))
    );

drop policy if exists "Escrita de médicos em topics do próprio banco" on public.topics;
create policy "Escrita de médicos em topics do próprio banco" on public.topics
    for all to authenticated
    using (doctor_user_id is not null and doctor_user_id = auth.uid())
    with check (
        doctor_user_id is not null and doctor_user_id = auth.uid()
        and public.is_doctor()
        and (company_id is null or company_id = public.user_company_id())
        and (patient_id is null or public.is_doctor_of_patient(patient_id))
    );

drop policy if exists "Escrita de médicos em virtues do próprio banco" on public.virtues;
create policy "Escrita de médicos em virtues do próprio banco" on public.virtues
    for all to authenticated
    using (doctor_user_id is not null and doctor_user_id = auth.uid())
    with check (
        doctor_user_id is not null and doctor_user_id = auth.uid()
        and public.is_doctor()
        and (company_id is null or company_id = public.user_company_id())
        and (patient_id is null or public.is_doctor_of_patient(patient_id))
    );

drop policy if exists "Escrita de médicos em audio_clips do próprio banco" on public.audio_clips;
create policy "Escrita de médicos em audio_clips do próprio banco" on public.audio_clips
    for all to authenticated
    using (public.is_admin() or (doctor_user_id is not null and doctor_user_id = auth.uid()))
    with check (
        public.is_admin()
        or (
            doctor_user_id is not null and doctor_user_id = auth.uid()
            and public.is_doctor()
            and (company_id is null or company_id = public.user_company_id())
            and (patient_id is null or public.is_doctor_of_patient(patient_id))
        )
    );

-- 3. "Modificação isolada por perfil" --------------------------------------
drop policy if exists "Modificação isolada por perfil em exercises" on public.exercises;
create policy "Modificação isolada por perfil em exercises"
    on public.exercises for all to authenticated
    using (
        user_id = auth.uid()
        or public.is_editor_or_admin()
        or (patient_id is not null and public.is_doctor_of_patient(patient_id))
        or (doctor_user_id is not null and doctor_user_id = auth.uid())
    )
    with check (
        public.is_editor_or_admin()
        or (
            public.is_doctor()
            and user_id = auth.uid()
            and (doctor_user_id is not null or patient_id is not null)
            and (patient_id is null or public.is_doctor_of_patient(patient_id))
            and (doctor_user_id is null or doctor_user_id = auth.uid())
            and (company_id is null or company_id = public.user_company_id())
        )
    );

drop policy if exists "Modificação isolada por perfil em medias" on public.medias;
create policy "Modificação isolada por perfil em medias"
    on public.medias for all to authenticated
    using (
        user_id = auth.uid()
        or public.is_editor_or_admin()
        or (doctor_user_id is not null and doctor_user_id = auth.uid())
    )
    with check (
        public.is_editor_or_admin()
        or (
            public.is_doctor()
            and user_id = auth.uid()
            and (doctor_user_id is not null or patient_id is not null)
            and (patient_id is null or public.is_doctor_of_patient(patient_id))
            and (doctor_user_id is null or doctor_user_id = auth.uid())
            and (company_id is null or company_id = public.user_company_id())
        )
    );

drop policy if exists "Modificação isolada por perfil em books" on public.books;
create policy "Modificação isolada por perfil em books"
    on public.books for insert to authenticated
    with check (
        public.is_editor_or_admin()
        or (
            public.is_doctor()
            and uploaded_by = auth.uid()
            and (doctor_user_id is not null or patient_id is not null)
            and (patient_id is null or public.is_doctor_of_patient(patient_id))
            and (doctor_user_id is null or doctor_user_id = auth.uid())
            and (company_id is null or company_id = public.user_company_id())
        )
    );

drop policy if exists "Atualização isolada por perfil em books" on public.books;
create policy "Atualização isolada por perfil em books"
    on public.books for update to authenticated
    using (
        uploaded_by = auth.uid()
        or public.is_editor_or_admin()
        or (patient_id is not null and public.is_doctor_of_patient(patient_id))
    )
    with check (
        public.is_editor_or_admin()
        or (
            public.is_doctor()
            and uploaded_by = auth.uid()
            and (doctor_user_id is not null or patient_id is not null)
            and (patient_id is null or public.is_doctor_of_patient(patient_id))
            and (doctor_user_id is null or doctor_user_id = auth.uid())
            and (company_id is null or company_id = public.user_company_id())
        )
    );

-- 4. Storage -----------------------------------------------------------------
-- Leitura de livros: o EXISTS em public.books roda com a RLS de books de quem
-- pede, então só encontra livros que a pessoa já pode ver (can_view_book).
-- Capa: mesma regra de deriveCoverPath() em book-reader.js
-- (covers/<nome do arquivo sem extensão>.jpg).
drop policy if exists "Livros: leitura por usuários logados" on storage.objects;
create policy "Livros: leitura por usuários logados" on storage.objects
    for select to authenticated
    using (
        bucket_id = 'books'
        and (
            public.is_editor_or_admin()
            or exists (
                select 1 from public.books b
                where ltrim(b.file_path, '/') = storage.objects.name
                   or 'covers/' || regexp_replace(regexp_replace(b.file_path, '^.*/', ''), '\.[^/.]+$', '') || '.jpg'
                      = storage.objects.name
            )
        )
    );

drop policy if exists "Livros: exclusão por admin, editor ou médico" on storage.objects;
create policy "Livros: exclusão por admin, editor ou médico" on storage.objects
    for delete to authenticated
    using (
        bucket_id = 'books'
        and (
            public.is_editor_or_admin()
            or (public.is_doctor() and (owner_id = auth.uid()::text or owner = auth.uid()))
        )
    );

drop policy if exists "Mídias: alteração por admin, editor ou médico" on storage.objects;
create policy "Mídias: alteração por admin, editor ou médico" on storage.objects
    for update to authenticated
    using (
        bucket_id = 'media_uploads'
        and (
            public.is_editor_or_admin()
            or (public.is_doctor() and (owner_id = auth.uid()::text or owner = auth.uid()))
        )
    );

drop policy if exists "Mídias: exclusão por admin, editor ou médico" on storage.objects;
create policy "Mídias: exclusão por admin, editor ou médico" on storage.objects
    for delete to authenticated
    using (
        bucket_id = 'media_uploads'
        and (
            public.is_editor_or_admin()
            or (public.is_doctor() and (owner_id = auth.uid()::text or owner = auth.uid()))
        )
    );

commit;
