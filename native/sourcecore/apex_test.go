// 作者：SHIXIAOYANG，2026/12/12。所有请求使用内存响应，不访问真实片源。
package core

import (
	"encoding/json"
	"io"
	"strings"
	"testing"
)

// 搜索只允许返回关键词命中，不接受热门目录或推荐作为搜索结果。
func TestApexSourcesUseKeywordSearch(t *testing.T) {
	cases := []struct {
		source, path, field, body string
		more                      bool
	}{
		{"huangguoai", "/api/search", "q", `{"status":1,"data":{"items":[{"id":1,"title":"目标剧"}],"pagination":{"pages":3}}}`, true},
		{"xingguo", "/novel-api/basedata/book/searchBook", "key", `{"code":0,"data":{"datalist":[{"id":1,"name":"目标剧"}],"page":{"totalCount":21}}}`, true},
		{"yaguo", "/v3/search", "", `{"code":"ok","data":{"theater":{"search_data":[{"id":1,"title":"目标剧"}],"recommend":[{"id":2,"title":"无关推荐"}]}}}`, false},
		{"bili", "/x/web-interface/wbi/search/type", "keyword", `{"code":0,"data":{"numPages":2,"result":[{"bvid":"BV123","title":"<em>目标</em>剧"}]}}`, true},
	}
	for _, item := range cases {
		transport := &testTransport{body: item.body}
		engine := newTestEngine(t, transport)
		engine.sources["yaguo"].(*yaguo).token = "fixture"
		raw := call(t, engine, Request{Action: "catalog", Source: item.source, Query: "目标剧", Page: 1}, true)
		var result Catalog
		if json.Unmarshal(raw, &result) != nil || len(result.Items) != 1 || result.Items[0].Title != "目标剧" || result.HasMore != item.more {
			t.Fatalf("%s 搜索结果或下一页错误", item.source)
		}
		if len(transport.requests) != 1 {
			t.Fatalf("%s 请求次数错误", item.source)
		}
		req := transport.requests[0]
		query := req.URL.Query()
		if req.URL.Path != item.path || (item.field != "" && query.Get(item.field) != "目标剧") {
			t.Fatal(item.source)
		}
		if item.source == "xingguo" && (query.Get("bookType") != "4" || query.Get("pageSize") != "20") {
			t.Fatal("星果搜索类型错误")
		}
		if item.source == "huangguoai" && query.Get("type") != "video" {
			t.Fatal("黄果搜索类型错误")
		}
		if item.source == "yaguo" {
			body, err := io.ReadAll(req.Body)
			if err != nil || req.Method != "POST" || string(body) != `{"text":"目标剧"}` {
				t.Fatal("芽果搜索正文错误")
			}
		}
	}
}

func TestApexHuangguoCatalogUsesAllPages(t *testing.T) {
	transport := &testTransport{body: `{"status":1,"data":{"items":[],"pagination":{"pages":2}}}`}
	engine := newTestEngine(t, transport)
	if len(huangguoaiCategoryList) != 21 {
		t.Fatal("黄果分类不完整")
	}
	for i, cat := range huangguoaiCategoryList {
		raw := call(t, engine, Request{Action: "catalog", Source: "huangguoai", Category: cat.ID, Page: 2}, true)
		var result Catalog
		if json.Unmarshal(raw, &result) != nil || result.HasMore {
			t.Fatal("末页仍在继续")
		}
		address := transport.requests[i].URL
		query := address.Query()
		if query.Get("page") != "2" || query.Get("size") != "36" {
			t.Fatal("黄果分页参数错误")
		}
		path := "/api/videos"
		switch cat.ID {
		case "":
			if query.Get("sort") != "hot" {
				t.Fatal("热门排序错误")
			}
		case "new":
			if query.Get("sort") != "new" {
				t.Fatal("上新排序错误")
			}
		case "original":
			if query.Get("is_original") != "1" {
				t.Fatal("原创筛选错误")
			}
		case "ai-duanju", "ai-manju":
			path += "/category/" + cat.ID
		default:
			path += "/tag/" + cat.ID
		}
		if address.Path != path {
			t.Fatal(cat.ID)
		}
	}
}

func TestApexBiliKeepsEpisodeIdentityAndRejectsOtherParts(t *testing.T) {
	transport := &testTransport{body: `{"code":0,"data":{"bvid":"BV123","title":"作品","pages":[{"cid":88,"part":"第一集"}]}}`}
	engine := newTestEngine(t, transport)
	request := Request{Action: "detail", Source: "bili", Drama: Drama{ID: "bili:BV123"}}
	raw := call(t, engine, request, true)
	if !strings.Contains(string(raw), `"id":"bili:BV123:BV123|88"`) {
		t.Fatal("分集键错误")
	}
	request.Action = "prepareHandoff"
	request.Chapter.ID = "bili:BV123:BV123|89"
	call(t, engine, request, false)
	if len(transport.requests) != 1 {
		t.Fatal("错误分集不应请求播放")
	}
	request.Chapter.ID = "bili:BV123:BV123|88"
	transport.body = `{"code":0,"data":{"durl":[{"url":"https://media.bilivideo.com/fixture.mp4"}]}}`
	call(t, engine, request, true)
	if transport.requests[1].URL.Query().Get("cid") != "88" {
		t.Fatal("分集选择错误")
	}
}
