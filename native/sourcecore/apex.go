// 作者：SHIXIAOYANG，2026/12/12。
package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/url"
	"strconv"
	"strings"

	"juhe/ordinarycore/hongguo/sdk/model"
)

// 由构建脚本在链接时写入，与签名清单使用同一份版本号。
var apexVersion = "apex-development"

// 关键词只走全库视频搜索，题材使用中文标签，不退回首页精选。
func huangguoListing(category, keyword string, page int) (string, url.Values) {
	query := url.Values{"page": {strconv.Itoa(page)}, "size": {"36"}}
	if keyword != "" {
		query.Set("type", "video")
		query.Set("q", keyword)
		return "/api/search", query
	}
	path := "/api/videos"
	query.Set("sort", "hot")
	switch category {
	case "":
	case "new":
		query.Set("sort", "new")
	case "original":
		query.Set("is_original", "1")
	case "ai-duanju", "ai-manju":
		path += "/category/" + category
	default:
		path += "/tag/" + url.PathEscape(category)
	}
	return path, query
}

// 芽果搜索只有一页。没有命中时也不能用推荐作品补齐。
func (source *yaguo) search(ctx context.Context, keyword string, page int) (Catalog, error) {
	result := Catalog{Page: page, Items: []Drama{}}
	if page > 1 {
		return result, nil
	}
	token, err := source.tokenValue(ctx)
	if err != nil {
		return result, err
	}
	body, err := json.Marshal(map[string]string{"text": keyword})
	if err != nil {
		return result, err
	}
	headers := source.headers(token)
	headers["Content-Type"] = "application/json"
	raw, err := postJSON(ctx, source.client, yaguoAPIBase+"/v3/search", yaguoSiteBase, headers, body)
	if err != nil {
		return result, err
	}
	var payload struct {
		Code string `json:"code"`
		Data struct {
			Theater struct {
				Matches []yaguoTheater `json:"search_data"`
			} `json:"theater"`
		} `json:"data"`
	}
	if json.Unmarshal(raw, &payload) != nil || payload.Code != "ok" || payload.Data.Theater.Matches == nil {
		return result, errors.New("芽果搜索结果格式无效")
	}
	// 以稳定身份去重，保持服务端顺序。
	seen := make(map[string]bool)
	for _, item := range payload.Data.Theater.Matches {
		drama, valid := dramaFromYaguo(item)
		if valid && !seen[drama.ID] {
			seen[drama.ID] = true
			result.Items = append(result.Items, drama)
		}
	}
	return result, nil
}

// 只保留同一播放模型中已支持的单文件清晰度，逐条核对主备媒体域名。
func apexStreams(playback *model.Playback, selected model.Stream, allowBytevc2 bool) []model.Stream {
	var streams []model.Stream
	for _, item := range playback.Streams {
		if item.Dash || item.HLS || item.Protected != selected.Protected {
			continue
		}
		if !allowBytevc2 && strings.EqualFold(strings.TrimSpace(item.Codec), "bytevc2") {
			continue
		}
		address, err := hongguoMediaURL(item.URL)
		if err != nil {
			continue
		}
		item.URL = address
		if item.BackupURL != "" {
			item.BackupURL, _ = hongguoMediaURL(item.BackupURL)
		}
		streams = append(streams, item)
	}
	return streams
}
