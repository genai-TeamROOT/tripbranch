# 배포 운영 문서

메인 저장소(`genai-TeamROOT/tripbranch`)의 운영 배포 구성과 일상 운영 절차를 적는다.
2026-12-28에 구축했다. 공모전 저장소(`tripbranch-contest`)의 배포 문서를 바탕으로
만들었고, 공모전 환경은 같은 날 철거했다.

```
브라우저
 ├ tripbranch.co.kr, www.tripbranch.co.kr  -> CloudFront -> S3 (프론트 정적 파일)
 └ api.tripbranch.co.kr                    -> 고정 IP -> EC2 t3.small
                                                         └ Caddy :443 (Let's Encrypt)
                                                             └ 127.0.0.1:8000 백엔드 컨테이너
```

- AWS 리전 `ap-northeast-2`(서울). CloudFront 인증서만 `us-east-1`.
- 도메인은 가비아 등록, DNS는 Cloudflare. **레코드는 전부 프록시를 끈 DNS only**다.
  프록시를 켜면 Caddy의 인증서 발급과 CloudFront 인증서가 깨진다.
- 배포는 GitHub Actions가 OIDC로 역할을 맡아 진행한다. 액세스 키를 쓰지 않는다.
- EC2에는 SSH 포트를 열지 않는다. 접속은 SSM Session Manager로만 한다.
- DB는 Supabase, 취향 근거 벡터는 Pinecone이다. **로컬 개발과 같은 프로젝트**를 쓴다.

---

# 배포

## 브랜치와 배포 시점

```
작업 브랜치  ->  develop  ->  (검수)  ->  main  ->  배포
```

- **`main`에 들어온 것만 배포된다.** develop에 머지해도 배포되지 않는다.
- 워크플로우는 경로 필터를 쓴다. `backend/**`가 바뀌면 백엔드만, `frontend/**`가
  바뀌면 프론트만 돈다. 워크플로우 파일 자체가 바뀌어도 돈다.
- **release PR 머지 커밋에 `[skip ci]`를 넣지 않는다.** 이전 보관용 release(#458,
  #460)에서 쓰던 습관인데, 넣으면 배포가 하나도 돌지 않는다.
- 수동 실행(Actions -> Run workflow)도 `main`에서만 된다. 다른 브랜치를 고르면 작업이
  건너뛰어지고, 그 조건을 지워도 IAM 역할을 맡지 못한다(아래 IAM 절).

## 백엔드 — `.github/workflows/deploy-backend.yml`

1. `backend/Dockerfile`로 이미지를 빌드해 ECR `tripbranch-backend`에 커밋 SHA와
   `latest` 태그로 올린다. CPU 전용 torch와 모델 가중치(ko-sroberta, SigLIP2)가 들어간다.
   빌드 증명서는 붙이지 않는다(`--provenance=false`) — 붙이면 ECR 항목이 배포마다 3개씩
   생겨 롤백할 이미지가 남지 않는다(아래 롤백 절).
2. SSM으로 EC2에 스크립트를 보낸다. 스크립트는 base64로 감싼다 — YAML -> bash ->
   JSON -> 원격 셸 네 단계를 거치며 이스케이프가 깨지기 때문이다.
3. EC2에서 기존 컨테이너를 지우고 새 이미지를 `--env-file /opt/tripbranch/.env`로
   띄운 뒤 `/api/health`를 5초 간격으로 최대 30회 확인한다.
4. 통과하면 만든 지 72시간이 지난 이미지를 정리한다.

배포 한 번에 약 6분 걸린다(2026-12-28 실측, 헬스체크는 2회 만에 통과).

## 프론트 — `.github/workflows/deploy-frontend.yml`

작업이 둘로 나뉘어 있다.

| 작업 | 권한 | 하는 일 |
| --- | --- | --- |
| `build` | `contents: read` | `npm ci`, 빌드, `dist`를 아티팩트로 올림 |
| `deploy` | `id-token: write` | 체크아웃 없이 아티팩트만 받아 S3 업로드, CloudFront 무효화 |

`npm ci`는 수백 개 패키지의 설치 스크립트를 실행한다. 같은 작업이 AWS 역할을 맡으면
패키지 하나만 오염돼도 그 코드가 역할 권한을 쓴다. 그래서 역할을 받는 작업에서는
npm 코드를 돌리지 않는다.

S3에 올릴 때 캐시 수명을 나눈다. `assets/`(파일명에 내용 해시가 붙음)만 1년 캐시,
나머지(`index.html`, `sw.js`, 아이콘 등)는 `no-cache`다. 서비스 워커를 오래 캐시하면
새 배포가 브라우저에 닿지 않는다.

AWS 액션(`configure-aws-credentials`, `amazon-ecr-login`)과 아티팩트 액션은 커밋 SHA로
고정했다. 업데이트는 자동으로 들어오지 않으니 올릴 때 SHA를 직접 바꾼다.

## GitHub 저장소 변수

Settings -> Secrets and variables -> Actions -> **Variables** 탭. 전부 Secrets가 아니라
Variables다. `VITE_*`는 브라우저로 내려가는 공개 값이고 나머지는 리소스 ID다.

| 이름 | 값 | 쓰는 곳 |
| --- | --- | --- |
| `S3_BUCKET` | `tripbranch-frontend` | frontend |
| `CLOUDFRONT_DISTRIBUTION_ID` | `E2LCL4VBW4C0JA` | frontend |
| `VITE_API_BASE_URL` | `https://api.tripbranch.co.kr/api` | frontend |
| `VITE_SUPABASE_URL` | Supabase 프로젝트 URL | frontend |
| `VITE_SUPABASE_PUBLISHABLE_KEY` | Supabase publishable 키 | frontend |
| `VITE_PHOTO_SEARCH_ENABLED` | 만들지 않음(사진 버튼 숨김) | frontend |

`VITE_API_BASE_URL` 끝에 `/api`가 붙는다. `VITE_*`는 빌드할 때 번들에 박히므로 값을
바꾸면 프론트를 다시 배포해야 한다. 백엔드 인스턴스 ID는 변수가 아니라
`deploy-backend.yml`의 `INSTANCE_ID`에 적혀 있다.

**서버 전용 키(`SUPABASE_SECRET_KEY`, `LLM_API_KEY`, `PINECONE_API_KEY` 등)는 GitHub에
올리지 않는다.** EC2의 `/opt/tripbranch/.env`에만 있다.

---

# 리소스

| 종류 | 이름 / ID | 비고 |
| --- | --- | --- |
| EC2 | `i-0be15e68a522ae11f` (`tripbranch-backend`) | t3.small, Amazon Linux 2023 x86_64, 30GB gp3 암호화, IMDSv2 필수 |
| 고정 IP | `api` A 레코드가 가리키는 주소 | |
| 보안 그룹 | `tripbranch-web-sg` | 인바운드 80·443만 |
| IAM 인스턴스 프로파일 | `tripbranch-ec2-role` | SSM Core + ECR 읽기 |
| ECR | `tripbranch-backend` | 수명주기: 최근 이미지 3개 보관. 배포 하나가 이미지 하나다(아래 롤백) |
| S3 | `tripbranch-frontend` | 퍼블릭 액세스 차단, CloudFront만 OAC로 읽음 |
| CloudFront | `E2LCL4VBW4C0JA` | 대체 도메인 `tripbranch.co.kr`, `www.tripbranch.co.kr` |
| CloudFront OAC | `tripbranch-frontend-oac` | |
| 응답 헤더 정책 | `tripbranch-security-headers` | HSTS, nosniff, X-Frame-Options DENY, Referrer-Policy, `Server` 제거 |
| ACM 인증서 | `tripbranch.co.kr` + `www` | **us-east-1**, DNS 검증 |
| IAM 역할 | `github-actions-deploy` | GitHub Actions용(아래) |

## Cloudflare DNS

| 형식 | 이름 | 값 | 용도 |
| --- | --- | --- | --- |
| A | `api` | EC2 고정 IP | 백엔드 |
| CNAME | `@` (루트) | CloudFront 배포 도메인 | 프론트 |
| CNAME | `www` | CloudFront 배포 도메인 | 프론트 |
| CNAME | `_…` (2개) | `….acm-validations.aws` | ACM 인증서 자동 갱신. **지우지 않는다** |
| MX | `@` | Cloudflare 메일 라우팅 | 메일 수신 |

## IAM 역할 `github-actions-deploy`

신뢰 정책은 **이 저장소의 `main` 브랜치**로 못박는다. 이 저장소는 immutable subject
claims가 꺼져 있어 `sub`에 숫자 ID가 붙지 않는다(공모전 저장소는 켜져 있어 형식이
달랐다). 확인: `gh api /repos/genai-TeamROOT/tripbranch/actions/oidc/customization/sub`.

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::577101745292:oidc-provider/token.actions.githubusercontent.com"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "token.actions.githubusercontent.com:aud": "sts.amazonaws.com",
          "token.actions.githubusercontent.com:sub": "repo:genai-TeamROOT/tripbranch:ref:refs/heads/main"
        }
      }
    }
  ]
}
```

권한은 인라인 정책 `main-deploy` 하나다. 리소스를 이 배포에 쓰는 것 넷으로 좁힌다.

| 권한 | 리소스 |
| --- | --- |
| ECR 로그인·푸시 | `tripbranch-backend` |
| `ssm:SendCommand` | 인스턴스 `i-0be15e68a522ae11f`, 문서 `AWS-RunShellScript` |
| SSM 결과 조회 | `*` |
| S3 목록·쓰기·삭제 | `tripbranch-frontend` |
| `cloudfront:CreateInvalidation` | `E2LCL4VBW4C0JA` |

인스턴스나 버킷을 새로 만들면 이 정책의 리소스와 `deploy-backend.yml`의 `INSTANCE_ID`를
함께 바꿔야 한다. 하나만 바꾸면 배포가 `InvalidInstanceId`나 `AccessDenied`로 실패한다.

---

# 서버 구성

## 처음 만들 때 한 것

```bash
sudo dnf install -y docker && sudo systemctl enable --now docker

# 스왑 2GB. 취향 모델이 상주해서 순간적으로 튈 때 OOM 대신 느려지게 한다.
sudo dd if=/dev/zero of=/swapfile bs=1M count=2048
sudo chmod 600 /swapfile && sudo mkswap /swapfile && sudo swapon /swapfile
echo '/swapfile none swap sw 0 0' | sudo tee -a /etc/fstab

# sshd를 끈다. 먼저 SSM 에이전트가 살아 있는지 본다 — 둘 다 죽으면 들어갈 길이 없다.
systemctl is-active amazon-ssm-agent
sudo systemctl stop sshd && sudo systemctl disable sshd && sudo systemctl mask sshd

sudo mkdir -p /opt/tripbranch /opt/caddy
sudo install -m 600 /dev/null /opt/tripbranch/.env
```

## 컨테이너 두 개

| 컨테이너 | 이미지 | 실행 옵션 |
| --- | --- | --- |
| `tripbranch-backend` | ECR `tripbranch-backend:<커밋 SHA>` | `-p 127.0.0.1:8000:8000 --env-file /opt/tripbranch/.env --restart unless-stopped` |
| `caddy` | `caddy:2` | `--network host -v /opt/caddy/Caddyfile:/etc/caddy/Caddyfile:ro -v caddy_data:/data -v caddy_config:/config --restart unless-stopped` |

백엔드는 `127.0.0.1`에만 열려 있어 외부에서 직접 닿지 않는다. Caddy가 host 네트워크로
80·443을 잡고 백엔드로 넘긴다. 둘 다 `unless-stopped`라 서버를 켜면 자동으로 뜬다.

`caddy_data` 볼륨에 인증서와 접근 로그(`/data/access.log`)가 있다. **이 볼륨을 지우면
인증서를 다시 발급받는다** — Let's Encrypt에는 발급 횟수 제한이 있다.

## Caddyfile — `/opt/caddy/Caddyfile`

```
api.tripbranch.co.kr {
	# 접근 로그. stdout 이 아니라 파일로 뺀다 — docker json-file 드라이버에 회전
	# 설정이 없어서 stdout 으로 두면 디스크가 무한히 찬다. Caddy 자체 회전을 쓴다.
	# /data 는 caddy_data 볼륨이라 컨테이너를 다시 띄워도 남는다.
	log {
		output file /data/access.log {
			roll_size 10MiB
			roll_keep 5
			roll_keep_for 720h
		}
		format json
	}

	header {
		Strict-Transport-Security "max-age=31536000"
		X-Content-Type-Options "nosniff"
		X-Frame-Options "DENY"
		Referrer-Policy "strict-origin-when-cross-origin"
		-Server
	}

	# FastAPI 문서 경로와 무인증 내부 통계는 엣지에서 떨군다. /api/chat 이
	# 무인증이라 스키마가 읽히면 자동화된 호출로 LLM 비용을 태울 수 있다.
	@blocked path /docs* /redoc* /openapi.json /api/feedback/stats /api/feedback/dislikes /api/trace/stats /api/agent-debug*
	respond @blocked 404

	reverse_proxy 127.0.0.1:8000
}
```

차단 목록의 이유:

| 경로 | 막는 이유 |
| --- | --- |
| `/docs`, `/redoc`, `/openapi.json` | API 스키마가 공개되면 자동화된 호출이 쉬워진다 |
| `/api/feedback/stats`, `/api/trace/stats` | 내부 운영 지표를 무인증으로 내보낸다 |
| `/api/feedback/dislikes` | 다른 사용자의 대화 내용과 세션 ID를 무인증으로 내보낸다(2026-12-28 발견) |
| `/api/agent-debug` | 개발용 경로인데 운영에도 등록된다 |

이 경로들은 개발자 화면(Ops 패널 등)이 쓰던 것이라, 운영 배포본의 해당 패널은 데이터를
불러오지 못한다. 로컬에서는 그대로 쓸 수 있다.

## 서버 `.env` — `/opt/tripbranch/.env`

`backend/.env.example`을 보고 채운다. **이 파일은 저장소에 올리지 않는다.** 권한은
600(root 전용)이다. 로컬 `backend/.env`와 다르게 두는 항목:

| 변수 | 운영 값 | 이유 |
| --- | --- | --- |
| `APP_ENV` | `production` | 개발자 라우터(`/api/dev/*`)를 등록하지 않는다 |
| `CORS_ALLOW_ORIGINS` | `https://tripbranch.co.kr,https://www.tripbranch.co.kr` | 프론트가 다른 출처다 |
| `PROVIDER_MODE` | `real` | |
| `STATE_STORE_BACKEND` | `supabase` | `memory`면 재배포마다 대화가 사라진다 |
| `TASTE_EVIDENCE_ENABLED` | `true` | 취향 근거 검색 |
| `PINECONE_API_KEY`, `PINECONE_INDEX_HOST` | 로컬과 같은 값 | 둘 중 하나라도 비면 취향 검색이 조용히 꺼진다 |
| `PINECONE_NAMESPACE` | 빈 값 | 적재가 기본 네임스페이스(`__default__`)에 돼 있다. 다르면 오류 없이 결과가 0건이 된다 |
| `PLACE_MOOD_ENABLED`, `PLACE_MOOD_WARMUP_ENABLED`, `PLACE_MOOD_RERANK_ENABLED` | `false` | 분위기·사진 검색을 끈다(아래 메모리 절) |
| `LANGFUSE_ENABLED`, `LANGFUSE_PROMPTS_ENABLED` | `false` | 같은 Langfuse 프로젝트라, 켜면 프롬프트를 고치는 순간 운영 동작이 바뀐다 |
| `RATE_LIMIT_ENABLED` | `true` | `/api/chat`이 무인증이라 공개 배포에서는 켠다 |
| `RATE_LIMIT_PATH_PREFIXES` | `/api/chat,/api/interpret,/api/recommendations,/api/transcribe,/api/places` | 비용이 드는 경로 전부. 카운터는 IP당 하나를 모든 경로가 나눠 쓴다 |
| `FAKE_*` | 빈 값 | |

**브라우저 Session Manager에 긴 내용을 붙여넣으면 중간에 잘린다.** 주석을 포함한 로컬
`.env`(약 21KB)는 잘렸고, 주석을 뺀 변수 줄만(약 3KB) 붙여넣어 해결했다.

```bash
sudo tee /opt/tripbranch/.env > /dev/null <<'EOF'
(변수 줄만 붙여넣기)
EOF
```

---

# 일상 운영

## 접속

AWS 콘솔 -> Systems Manager -> Session Manager -> 세션 시작 -> `tripbranch-backend`.

## 로그

```bash
sudo docker logs --tail 100 tripbranch-backend
sudo docker logs --since 1h tripbranch-backend 2>&1 | grep -E 'WARNING|ERROR'

# 접근 로그 (요청마다 JSON 한 줄)
sudo tail -n 50 /var/lib/docker/volumes/caddy_data/_data/access.log
```

## `.env` 바꾸기

`--env-file`은 **컨테이너를 만들 때 한 번 읽는다.** `docker restart`로는 바뀐 값이
반영되지 않는다. 지금 이미지로 컨테이너를 다시 만든다.

```bash
sudo vi /opt/tripbranch/.env
IMAGE=$(sudo docker inspect tripbranch-backend --format '{{.Config.Image}}')
sudo docker rm -f tripbranch-backend
sudo docker run -d --name tripbranch-backend --restart unless-stopped \
  -p 127.0.0.1:8000:8000 --env-file /opt/tripbranch/.env "$IMAGE"
curl -fsS http://127.0.0.1:8000/api/health
```

## Caddyfile 바꾸기

**`sed -i`로 고치면 반영되지 않는다.** 파일 하나를 bind mount했는데, `sed -i`는 새 파일을
만들어 바꿔치기해서 컨테이너는 옛 파일을 계속 본다. `caddy reload`를 해도 옛 내용이다
(2026-12-28 실제로 겪었다).

편집기도 마찬가지일 수 있다. vi는 설정에 따라 저장할 때 새 파일로 바꿔치기한다.
**가장 확실한 방법은 고친 뒤 컨테이너를 재시작하는 것이다.**

```bash
sudo cp -p /opt/caddy/Caddyfile /opt/caddy/Caddyfile.bak-$(date +%Y%m%d%H%M%S)
sudo vi /opt/caddy/Caddyfile
sudo docker restart caddy        # 몇 초 끊김. 인증서는 caddy_data 볼륨에 있어 유지된다
```

끊김 없이 바꾸려면 **같은 파일에 내용을 덮어쓰고**(`tee`로 쓰면 파일이 바뀌지 않고
내용만 바뀐다) 다시 읽힌다. 2026-12-28 `/api/feedback/dislikes` 차단은 이 방식으로
재시작 없이 반영했다.

```bash
sudo cp -p /opt/caddy/Caddyfile /tmp/Caddyfile.new
sudo vi /tmp/Caddyfile.new
sudo tee /opt/caddy/Caddyfile < /tmp/Caddyfile.new > /dev/null
sudo docker exec caddy caddy validate --config /etc/caddy/Caddyfile
sudo docker exec caddy caddy reload --config /etc/caddy/Caddyfile
```

반영됐는지는 컨테이너 안의 파일로 확인한다.

```bash
sudo docker exec caddy cat /etc/caddy/Caddyfile
```

## 롤백

ECR에 **최근 배포 이미지 3개**가 남는다(수명주기 "최근 3개 보관"). 배포 이미지는 커밋
SHA로 태그된다.

**2026-12-28 #467 이전 배포는 ECR에서 되돌릴 수 없다.** 그전에는 빌드가 증명서를 붙여
배포 한 번에 ECR 항목이 3개(목록·이미지·증명서) 생겼고, 그래서 매 배포마다 직전 배포가
지워졌다. #467에서 `--provenance=false`로 바꾼 뒤 첫 배포(`9bc06524`)는 항목 1개만
생기는 것을 확인했다. 그 뒤 배포 3번이 지나면 남은 3개가 모두 되돌릴 수 있는 이미지가
된다.

남아 있는 이미지 확인:

```bash
aws ecr describe-images --region ap-northeast-2 --repository-name tripbranch-backend \
  --query 'sort_by(imageDetails,&imagePushedAt)[].[imagePushedAt,imageTags[0],imageManifestMediaType]' \
  --output text
```

형식이 `application/vnd.docker.distribution.manifest.v2+json`인 것이 되돌릴 수 있는
배포 이미지다.

서버에서 되돌리기:

```bash
REGISTRY=577101745292.dkr.ecr.ap-northeast-2.amazonaws.com
IMAGE=$REGISTRY/tripbranch-backend:<되돌릴 커밋 SHA>
aws ecr get-login-password --region ap-northeast-2 | sudo docker login --username AWS --password-stdin $REGISTRY
sudo docker pull "$IMAGE"
sudo docker rm -f tripbranch-backend
sudo docker run -d --name tripbranch-backend --restart unless-stopped \
  -p 127.0.0.1:8000:8000 --env-file /opt/tripbranch/.env "$IMAGE"
curl -fsS http://127.0.0.1:8000/api/health
```

ECR에 없으면 서버에 받아둔 이미지(`sudo docker images | grep tripbranch-backend`)를 쓴다.
배포 워크플로우가 만든 지 72시간이 지난 이미지를 지우므로 그 안에서만 남아 있다. 둘 다
없으면 되돌릴 커밋을 `main`에 올려 다시 빌드한다(약 6분).

**되돌린 상태는 다음 `main` 배포에서 덮어써진다.** 원인을 고친 커밋을 `main`에 올리기
전까지는 배포를 미룬다.

## 서버 켜기·끄기

```bash
aws ec2 stop-instances  --region ap-northeast-2 --instance-ids i-0be15e68a522ae11f
aws ec2 start-instances --region ap-northeast-2 --instance-ids i-0be15e68a522ae11f
```

꺼져 있어도 디스크와 고정 IP 요금은 나간다. 켜면 두 컨테이너가 자동으로 뜬다.
인스턴스 유형을 바꾸려면 끈 상태에서 콘솔 -> 인스턴스 설정 -> 인스턴스 유형 변경.
고정 IP, 디스크, `.env`는 그대로다.

## 프론트 캐시

- 프론트는 PWA라 한 번 방문한 브라우저는 화면 파일을 기기에 저장한다. 서버나 도메인을
  없애도 저장된 화면이 한동안 뜬다.
- 탭 아이콘이 안 바뀌면 Cmd+Shift+R.
- 메신저(카카오톡 등)는 링크 미리보기를 캐시한다. 바꾼 미리보기가 안 뜨면 각 서비스의
  캐시 갱신 도구로 지운다.

## Supabase Auth

Authentication -> URL Configuration.

| 항목 | 값 |
| --- | --- |
| Site URL | `https://tripbranch.co.kr` |
| Redirect URLs | `http://localhost:5173/**`, `https://tripbranch.co.kr/**`, `https://www.tripbranch.co.kr/**` |

이메일 가입 확인은 `/login`, 비밀번호 재설정은 `/reset-password/new`로 돌아온다.
허용 목록에 없으면 Site URL로 보내진다.

---

# 실측값 (2026-12-28)

추정이 아니라 배포 후 잰 값이다. 무언가 무거워졌는지 판단하는 기준선이다.

| 항목 | 값 |
| --- | --- |
| 백엔드 이미지 | ECR 압축 기준 약 2.3GB, 서버 디스크 3.65GB |
| 백엔드 컨테이너 메모리 | 기동 직후 496MB, 몇 시간 뒤 556MB (취향 모델 상주, 사진 모델 미적재) |
| 서버 메모리 | 1,909MB 중 769~792MB 사용, 스왑 3~10MB |
| 취향 모델 적재 | 기동 직후 백그라운드로 1.1~1.5초 |
| Caddy 컨테이너 메모리 | 14~39MB |
| 디스크 | 30GB 중 12GB |
| 백엔드 배포 시간 | 약 6분 |
| `/api/health` | 0.06초 |

**분위기·사진 기능을 끈 이유.** 사진 모델(SigLIP2)까지 올리면 9월 실측으로 메모리
피크가 약 1,570MB였다. t3.small(1,909MB)에 스왑을 두면 버틸 수는 있지만 여유가 거의
없어 일단 껐다. 이미지에는 모델이 들어 있으므로 켤 때는 `.env`에서
`PLACE_MOOD_ENABLED=true`로 바꾸고 컨테이너를 다시 만들면 된다(위 `.env` 절).
켠 뒤 메모리를 다시 잰다.

화면의 사진 버튼도 따로 숨겨 두었다. 서버를 켠 뒤 저장소 변수
`VITE_PHOTO_SEARCH_ENABLED=true`를 추가하고 프론트를 다시 배포해야 버튼이 보인다.

---

# 비용과 호출 제한

- 월 비용은 정가 기준 약 $27(서버 약 $19, 디스크 약 $2.7, 고정 IP 약 $3.7, 나머지
  몇 달러). 꺼두면 디스크와 고정 IP만 나가 약 $7.
- **요청 제한은 IP당 1분 20회뿐이다.** 하루·전체 횟수 제한은 없다. 여러 IP로 나눠
  부르거나 한도 안에서 계속 부르면 그만큼 Gemini 요금이 나간다. Gemini 쪽 예산 알림과
  할당량이 마지막 상한이다.
- 요청 제한은 프로세스 메모리에 센다. 워커나 서버를 늘리면 한도가 그 수만큼 늘어난 것처럼
  동작하고, 재배포하면 카운터가 초기화된다.

---

# 트러블슈팅

| 증상 | 원인 | 조치 |
| --- | --- | --- |
| 배포가 SSM 단계에서 `InvalidInstanceId` | `deploy-backend.yml`의 `INSTANCE_ID`가 없는 인스턴스를 가리킨다 | 인스턴스 ID와 IAM `main-deploy` 정책을 함께 고친다 |
| 배포가 `Not authorized to perform sts:AssumeRoleWithWebIdentity` | `main`이 아닌 브랜치에서 실행했거나 신뢰 정책의 `sub`가 틀렸다 | `main`에서 실행한다 |
| 화면이 "네트워크 오류"만 보인다 | 백엔드가 꺼졌거나 CORS 허용 출처가 틀렸다 | `/api/health`, `.env`의 `CORS_ALLOW_ORIGINS` |
| 채팅이 429 | 요청 제한(IP당 1분 20회) | 1분 기다린다. 정상 사용자가 자주 걸리면 `RATE_LIMIT_REQUESTS`를 올린다 |
| 취향 근거가 안 나온다 | Pinecone 변수가 비었거나 네임스페이스가 다르다 | 백엔드 로그의 "취향 임베딩 모델 적재", `PINECONE_*` 이름과 길이 |
| 카페·음식점 이미지와 상세가 비어 있다 | 카드 이미지와 상세는 Supabase `places`에서만 읽는데, 2026-09-05 이후 동기화가 멈췄고 그 전부터 빠진 장소도 있다 | `places` 재동기화(조사 중) |
| Caddyfile을 고쳤는데 그대로다 | 편집 방식 때문에 파일이 바꿔치기돼 컨테이너가 옛 파일을 본다 | `docker restart caddy` |
| `.env`를 고쳤는데 그대로다 | `docker restart`는 `--env-file`을 다시 읽지 않는다 | 컨테이너를 다시 만든다 |
| 사진 버튼이 503 | 분위기·사진 기능을 껐다(`photo_search_unavailable`) | 의도된 동작 |
