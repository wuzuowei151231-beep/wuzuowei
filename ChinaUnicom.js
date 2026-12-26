// 中国联通营销清理：清空首页瀑布流/服务大厅营销位/我的页推荐等服务端下发模块
(function () {
  var body = $response.body;
  if (!body) { $done({}); return; }
  var obj;
  try { obj = JSON.parse(body); } catch (e) { $done({}); return; }
  var url = $request.url;
  function clearLists(o) {
    if (!o || typeof o !== "object") return;
    for (var k in o) {
      var v = o[k];
      if (Array.isArray(v) && /^(pageList|topList|bottomList|list|waterfallList|recommendList|bannerList|adList|marketingList)$/i.test(k)) {
        o[k] = [];
      } else if (v && typeof v === "object") {
        clearLists(v);
      }
    }
  }
  if (/homePopUpActivity|queryPopInfo|copywritingAdvertisement|myRecommend/.test(url)) {
    if (obj.data !== undefined) obj.data = null;
  } else {
    clearLists(obj);
    if (obj.data && typeof obj.data === "object") {
      if (obj.data.hiddenTop !== undefined) obj.data.hiddenTop = true;
      if (obj.data.hiddenBottom !== undefined) obj.data.hiddenBottom = true;
    }
  }
  $done({ body: JSON.stringify(obj) });
})();
