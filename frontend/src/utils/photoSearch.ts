/*
 * 역할: 사진으로 장소 찾기 버튼을 사용자 화면에 보여줄지 정한다.
 * 입력: VITE_PHOTO_SEARCH_ENABLED 환경변수.
 * 출력: 보여주면 true.
 * 호출 시점: HomePage와 ChatPage가 입력창을 그릴 때.
 *
 * 운영 서버는 메모리 때문에 사진 검색을 꺼 두었다(PLACE_MOOD_ENABLED=false,
 * docs/deploy.md). 버튼만 남아 있으면 누를 때마다 오류가 난다. **값이 없으면
 * 숨긴다** — 배포 변수를 빠뜨렸을 때 동작하지 않는 버튼이 나가지 않게 한다.
 */
export function isPhotoSearchEnabled(): boolean {
  return import.meta.env.VITE_PHOTO_SEARCH_ENABLED?.trim() === "true";
}
