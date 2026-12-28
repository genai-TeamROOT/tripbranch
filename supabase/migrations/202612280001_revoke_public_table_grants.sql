begin;

-- Supabase는 public 스키마에 새 테이블을 만들면 anon·authenticated에 모든 테이블
-- 권한을 기본으로 준다. 다른 테이블은 만들 때 회수했는데 아래 세 테이블만 빠져
-- 있었다(2026-12-28 배포 보안 점검에서 발견).
--
-- 세 테이블 모두 RLS가 켜져 있고 정책이 없어 공개 키로는 지금도 행을 읽거나 바꿀
-- 수 없다. 다만 막는 장치가 RLS 하나뿐이라, RLS를 끄거나 정책을 잘못 추가하면 바로
-- 열린다. 다른 테이블처럼 테이블 권한에서도 막는다.
--
-- 백엔드와 keepalive 워크플로는 Secret Key(service_role)로 접근하므로 영향이 없다.
revoke all on table public.keepalive_pings from anon, authenticated;
revoke all on table public.municipal_parking_lots from anon, authenticated;
revoke all on table public.public_toilets from anon, authenticated;

commit;
