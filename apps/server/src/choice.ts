function page(title: '切换账号' | '返回应用', body: string) {
  return (
    '<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">' +
    `<title>${title} · Jotfinch</title><style>` +
    '*{box-sizing:border-box}body{margin:0;min-height:100dvh;display:grid;place-items:center;padding:24px;background:#f5f4f0;color:#222326;font:15px/1.6 system-ui,sans-serif}' +
    'main{width:min(100%,390px);background:white;border:1px solid #0000000a;box-shadow:0 15px 50px #00000010;border-radius:24px;padding:32px;text-align:center}' +
    '.brand{display:flex;align-items:center;justify-content:center;gap:8px;font-size:16px;font-weight:600}img{width:38px;height:38px}h1{font-size:22px;margin:23px 0 10px}' +
    'p{color:#676768;margin:0 0 25px}button,a{display:block;text-decoration:none;width:100%;font:inherit;font-weight:600;color:#25231c;cursor:pointer;border:0;background:#ffce55;padding:11px 8px;border-radius:12px}' +
    'button+button{margin-top:10px;background:#f4f4f6}button:hover,a:hover{filter:brightness(.96)}button:focus-visible,a:focus-visible{outline:3px solid #bc7900;outline-offset:2px}' +
    '@media(prefers-color-scheme:dark){body{background:#161616;color:#f9f9f9}main{background:#242426}p{color:#c8c8ca}button+button{background:#39393b;color:white}}' +
    '</style></head><body><main><div class="brand"><img src="/finch.svg" alt="">Jotfinch</div>' +
    `<h1>${title}</h1>${body}</main></body></html>`
  )
}

export function choicePage(state: string) {
  // State is a newly generated base64url token.
  return page(
    '切换账号',
    '<p>如需使用其他账号，请先退出此浏览器中的 Aimo 统一登录。其他 Aimo 应用可能需要重新登录。</p>' +
      '<form action="/api/auth/oidc/choose" method="post"><input type="hidden" name="state" value="' +
      state +
      '">' +
      '<button name="choice" value="keep">继续使用当前统一账号</button><button name="choice" value="end">退出 Aimo 并切换</button></form>',
  )
}

export function returnPage(link: string, nonce: string) {
  // The server builds this fixed-scheme link with URLSearchParams and a one-use code.
  const href = link.replaceAll('&', '&amp;').replaceAll('"', '&quot;')
  return page(
    '返回应用',
    '<p>请在一分钟内回到 Jotfinch 完成登录。若未自动跳转，请点下方按钮。</p>' +
      `<a id="open" href="${href}">返回 Jotfinch</a>` +
      `<script nonce="${nonce}">location.replace(document.getElementById("open").href)</script>`,
  )
}
