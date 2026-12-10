// Deploy lookup-book with legacy Verify JWT disabled; access is checked against the private link on every request.
const cors={"Access-Control-Allow-Origin":"https://fraing.github.io","Access-Control-Allow-Headers":"authorization, apikey, content-type, x-client-info","Access-Control-Allow-Methods":"POST, OPTIONS"};
const response=(v:unknown,status=200)=>new Response(JSON.stringify(v),{status,headers:{...cors,"Content-Type":"application/json; charset=utf-8","Cache-Control":"no-store"}});
const hosts=new Set(["product.kyobobook.co.kr","www.kyobobook.co.kr","www.yes24.com","yes24.com","m.yes24.com","www.aladin.co.kr","aladin.co.kr","www.ypbooks.co.kr","ypbooks.co.kr"]);
function decode(s:string){return s.replace(/&(#x[0-9a-f]+|#\d+|amp|quot|apos|lt|gt|nbsp);/gi,(_,k)=>{if(k.startsWith("#")){const c=k[1].toLowerCase()==="x"?parseInt(k.slice(2),16):parseInt(k.slice(1),10);return c>0&&c<=0x10ffff?String.fromCodePoint(c):"";}return ({amp:"&",quot:'"',apos:"'",lt:"<",gt:">",nbsp:" "} as Record<string,string>)[k.toLowerCase()]||""}).trim()}
function metadata(html:string){const map=new Map<string,string>();for(const m of html.matchAll(/<meta\b[^>]*>/gi)){const a=new Map<string,string>();for(const x of m[0].matchAll(/([\w:-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))/g))a.set(x[1].toLowerCase(),decode(x[2]??x[3]??x[4]??""));const k=(a.get("property")||a.get("name")||a.get("itemprop")||"").toLowerCase();if(k&&a.has("content"))map.set(k,a.get("content")!);}
let title=map.get("og:title")||map.get("twitter:title")||"", author=map.get("book:author")||map.get("author")||"", publisher=map.get("book:publisher")||map.get("publisher")||"", price:null|number=null;
function nameOf(v:any):string{if(Array.isArray(v))return v.map(nameOf).filter(Boolean).join(", ");if(typeof v==="string")return v.trim();if(v&&typeof v.name==="string")return v.name.trim();return "";}
function readPrice(v:unknown){if(v===null||v===undefined)return null;const s=String(v).trim().replace(/,/g,"");if(!/^\d+(?:\.0+)?$/.test(s))return null;const n=Number(s);return Number.isSafeInteger(n)&&n>0&&n<=10000000?n:null}
const currency=map.get("product:price:currency")||map.get("og:price:currency")||map.get("pricecurrency");
if(!currency||currency.toUpperCase()==="KRW")price=readPrice(map.get("product:price:amount")||map.get("og:price:amount")||map.get("price"));
function inspect(v:any,depth=0){if(depth>7||!v||typeof v!=="object")return;if(Array.isArray(v)){v.forEach(x=>inspect(x,depth+1));return;}const types=Array.isArray(v["@type"])?v["@type"]:[v["@type"]];if(types.some((x:any)=>x==="Book"||x==="Product")){if(typeof v.name==="string"&&v.name.trim())title=v.name.trim();author=nameOf(v.author)||author;publisher=nameOf(v.publisher)||publisher;const offers=Array.isArray(v.offers)?v.offers:[v.offers];for(const o of offers){if(o&&String(o.priceCurrency||"KRW").toUpperCase()==="KRW"){const n=readPrice(o.price);if(n!==null){price=n;break;}}}}if(v["@graph"])inspect(v["@graph"],depth+1);if(v.mainEntity)inspect(v.mainEntity,depth+1);}
for(const m of html.matchAll(/<script\b[^>]*type\s*=\s*["']application\/ld\+json["'][^>]*>([\s\S]*?)<\/script>/gi)){try{inspect(JSON.parse(m[1]))}catch{}}
return {title:title.slice(0,250),author:author.slice(0,250),publisher:publisher.slice(0,250),price};}
Deno.serve(async(req)=>{
if(req.method==="OPTIONS")return new Response(null,{headers:cors});
if(req.method!=="POST")return response({error:"Method not allowed"},405);
try{
const input=await req.json();if(typeof input.access_token!=="string"||!/^[a-f0-9]{64}$/.test(input.access_token))return response({error:"팀 전용 링크가 필요합니다."},403);
const project=Deno.env.get("SUPABASE_URL"),key=Deno.env.get("SUPABASE_ANON_KEY");if(!project||!key)return response({error:"서버 설정이 필요합니다."},500);
const check=await fetch(project+"/rest/v1/rpc/book_get_link",{method:"POST",headers:{Authorization:"Bearer "+key,apikey:key,"Content-Type":"application/json"},body:JSON.stringify({access_token:input.access_token}),signal:AbortSignal.timeout(5000)});
if(!check.ok)return response({error:"팀 전용 링크를 확인하세요."},403);await check.body?.cancel();
if(typeof input.url!=="string"||input.url.length>2048)return response({error:"도서 링크를 확인하세요."},400);
let u=new URL(input.url);
function allowed(v:URL){return v.protocol==="https:"&&hosts.has(v.hostname)&&!v.username&&!v.password&&!v.port;}
if(!allowed(u))return response({error:"지원되는 서점의 HTTPS 상품 링크를 입력하세요."},400);
let page:Response|undefined;
for(let n=0;n<3;n++){page=await fetch(u,{redirect:"manual",headers:{"User-Agent":"BookPurchase/1.0","Accept":"text/html","Accept-Language":"ko-KR,ko;q=0.9"},signal:AbortSignal.timeout(7000)});if(page.status>=300&&page.status<400){const next=page.headers.get("location");await page.body?.cancel();if(!next)return response({error:"서점 이동 주소를 확인할 수 없습니다."},422);u=new URL(next,u);if(!allowed(u))return response({error:"지원하지 않는 이동 주소입니다."},422);page=undefined;continue;}break;}
if(!page?.ok||!page.body||!(page.headers.get("content-type")||"").includes("text/html"))return response({error:"서점에서 상품 정보 조회를 허용하지 않았습니다."},422);
const reader=page.body.getReader();const chunks:Uint8Array[]=[];let size=0;while(true){const {value,done}=await reader.read();if(done)break;size+=value.length;if(size>2_000_000){await reader.cancel();break;}chunks.push(value);}
const bytes=new Uint8Array(chunks.reduce((n,c)=>n+c.length,0));let off=0;for(const c of chunks){bytes.set(c,off);off+=c.length;}
const ct=page.headers.get("content-type")||"";let html=new TextDecoder(/euc-kr|ks_c_5601|cp949/i.test(ct)?"euc-kr":"utf-8").decode(bytes);
if(!/euc-kr|ks_c_5601|cp949/i.test(ct)&&/<meta[^>]+charset\s*=\s*["']?(?:euc-kr|ks_c_5601)/i.test(html))html=new TextDecoder("euc-kr").decode(bytes);
const data=metadata(html);if(!data.title&&!data.price)return response({error:"상품 정보를 찾지 못했습니다. 직접 입력하세요."},422);return response(data);
}catch{return response({error:"정보를 확인할 수 없습니다. 링크나 상품 정보를 직접 입력해 주세요."},422);}
});
