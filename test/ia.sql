\set ON_ERROR_STOP 0
insert into auth.users (id,email,senha) values ('11111111-1111-1111-1111-111111111111','d@x.com','x') on conflict do nothing;
insert into plataforma_admins values ('11111111-1111-1111-1111-111111111111') on conflict do nothing;
set role authenticated; select set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',false);
select (plataforma_criar_restaurante('ia-teste','Choperia IA','dono','Dono','secreta1')->>'id') as rid \gset
select plataforma_publicar(:'rid'::uuid, '{"name":"Choperia","options":{}}'::jsonb,
 '[{"id":"lin","nome":"Linguiça","preco":40,"variantes":[],"adicionais":[],"esgotado":false},{"id":"chope","nome":"Chope","preco":12,"variantes":[],"adicionais":[],"esgotado":false},{"id":"par","nome":"Parado","preco":9,"variantes":[],"adicionais":[],"esgotado":false}]'::jsonb) is not null as publicou;
reset role; set role anon;
select (staff_login('ia-teste','dono','secreta1')->>'token') as tok \gset
\echo '--- 1 status (esperado limite 15, restante 15)'
select admin_ia_status(:'tok'::uuid);
\echo '--- 2 contexto consome 1 (restante 14), chaves dos dados'
select admin_ia_contexto(:'tok'::uuid, 30) ->> 'restante' restante, (select array_agg(k order by k) from jsonb_object_keys(admin_ia_contexto(:'tok'::uuid, 30)->'dados') k) chaves;
\echo '--- 3 devolver (restante volta 14 -> 13 após 2 consumos e 1 devolução)'
select admin_ia_devolver(:'tok'::uuid);
\echo '--- 4 limite: baixa para 2 e estoura (esperado erro na 3a)'
reset role; update restaurantes set ia_limite_semana = 2 where slug='ia-teste'; delete from ia_uso; set role anon;
select admin_ia_contexto(:'tok'::uuid) ->> 'restante';
select admin_ia_contexto(:'tok'::uuid) ->> 'restante';
select admin_ia_contexto(:'tok'::uuid) ->> 'restante';
\echo '--- 5 desligado (limite 0) e token inválido'
reset role; update restaurantes set ia_limite_semana = 0 where slug='ia-teste'; set role anon;
select admin_ia_contexto(:'tok'::uuid);
select admin_ia_contexto('00000000-0000-0000-0000-000000000000'::uuid);
\echo '--- 6 o anon não lê ia_uso direto (esperado: permission denied)'
select * from ia_uso;
