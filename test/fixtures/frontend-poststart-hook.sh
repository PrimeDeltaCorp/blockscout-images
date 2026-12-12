set -e
[ -f /app/.next/server/pages/api/proxy.js ]
[ -f /app/.next/server/pages/api/media-type.js ]
echo 'const h=async(e,t)=>{t.statusCode=404;t.end("Not Found")};module.exports={handler:h,routeModule:{render:h}};' > /app/.next/server/pages/api/proxy.js
echo 'const h=async(e,t)=>{t.setHeader("content-type","application/json");t.end("{}")};module.exports={handler:h,routeModule:{render:h}};' > /app/.next/server/pages/api/media-type.js
grep -qF 'width:{base:"120px",lg:!1===t?"120px":"30px",xl:t?"30px":"120px"}' /app/.next/static/chunks/pages/_app-*.js
grep -qF 'height:{base:"24px",lg:!1===t?"24px":"30px",xl:t?"30px":"24px"}' /app/.next/static/chunks/pages/_app-*.js
for f in /app/.next/static/chunks/pages/_app-*.js; do
  sed -i \
    -e 's|width:{base:"120px",lg:!1===t?"120px":"30px",xl:t?"30px":"120px"}|width:{base:"180px",lg:!1===t?"180px":"36px",xl:t?"36px":"180px"}|g' \
    -e 's|height:{base:"24px",lg:!1===t?"24px":"30px",xl:t?"30px":"24px"}|height:{base:"36px",lg:!1===t?"36px":"36px",xl:t?"36px":"36px"}|g' \
    "$f"
done
grep -qF 'width:{base:"180px",lg:!1===t?"180px":"36px",xl:t?"36px":"180px"}' /app/.next/static/chunks/pages/_app-*.js
grep -qF 'height:{base:"36px",lg:!1===t?"36px":"36px",xl:t?"36px":"36px"}' /app/.next/static/chunks/pages/_app-*.js
echo "NetworkLogo patched to 180x36"
