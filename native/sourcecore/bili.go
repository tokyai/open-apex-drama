// 作者：SHIXIAOYANG，2026/12/12。
package core

import (
	"context"
	"encoding/json"
	"errors"
	"html"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
)

// B 站仅使用公开游客接口。合集和分 P 的键必须与本地历史记录一致。
type bili struct {
	client *http.Client
	cache  *detailCache
}

const biliReferer = "https://www.bilibili.com/"

var biliID = regexp.MustCompile(`^BV[A-Za-z0-9]{1,30}$`)
var biliMarkup = regexp.MustCompile(`<[^>]*>`)

func biliTitle(value string) string {
	return strings.TrimSpace(html.UnescapeString(biliMarkup.ReplaceAllString(value, "")))
}

func (source *bili) categories() []Category {
	return []Category{{"", "热门短剧"}}
}

// 接口业务错误不能当作空结果，保留由壳回退的机会。
func (source *bili) get(ctx context.Context, path string, query url.Values, target any) error {
	address := "https://api.bilibili.com" + path + "?" + query.Encode()
	raw, err := readHTTP(ctx, source.client, address, biliReferer)
	if err != nil {
		return err
	}
	var response struct {
		Code numberText      `json:"code"`
		Data json.RawMessage `json:"data"`
	}
	if json.Unmarshal(raw, &response) != nil || response.Code.text() != "0" || json.Unmarshal(response.Data, target) != nil {
		return errors.New("B站未返回可用的游客数据")
	}
	return nil
}

type biliVideo struct {
	BVID        string     `json:"bvid"`
	Title       string     `json:"title"`
	Pic         string     `json:"pic"`
	Description string     `json:"description"`
	Desc        string     `json:"desc"`
	Category    string     `json:"typename"`
	CID         numberText `json:"cid"`
	Season      struct {
		ID numberText `json:"id"`
	} `json:"ugc_season"`
	Owner struct {
		MID numberText `json:"mid"`
	} `json:"owner"`
	Pages []struct {
		CID  numberText `json:"cid"`
		Part string     `json:"part"`
	} `json:"pages"`
}

func (video *biliVideo) drama() Drama {
	return Drama{MetadataSchema: 1, ID: "bili:" + video.BVID, Source: "bili", SourceID: video.BVID,
		Title: biliTitle(video.Title), Cover: video.Pic, Description: video.Description, Category: video.Category}
}

func (source *bili) catalog(ctx context.Context, request Request) (Catalog, error) {
	page := request.Page
	if page == 0 {
		page = 1
	}
	result := Catalog{Items: []Drama{}, Page: page}
	if page < 1 || request.Category != "" {
		return result, errors.New("B站分页或分类无效")
	}
	keyword := strings.TrimSpace(request.Query)
	if keyword == "" {
		keyword = "短剧"
	}
	query := url.Values{"search_type": {"video"}, "keyword": {keyword}, "page": {strconv.Itoa(page)}}
	var data struct {
		Result []biliVideo `json:"result"`
		Pages  numberText  `json:"numPages"`
	}
	err := source.get(ctx, "/x/web-interface/wbi/search/type", query, &data)
	if err != nil {
		return result, err
	}
	for _, video := range data.Result {
		item := video.drama()
		if item.Title != "" && biliID.MatchString(video.BVID) {
			result.Items = append(result.Items, item)
		}
	}
	result.HasMore = data.Pages.integer() > page
	return result, nil
}

// 所有详情和单集请求都校验返回的视频身份。
func (source *bili) view(ctx context.Context, bvid string) (biliVideo, error) {
	var video biliVideo
	if !biliID.MatchString(bvid) {
		return video, errors.New("B站视频标识无效")
	}
	err := source.get(ctx, "/x/web-interface/wbi/view", url.Values{"bvid": {bvid}}, &video)
	if err != nil {
		return video, err
	}
	if video.BVID != bvid {
		return video, errors.New("B站视频与请求不符")
	}
	return video, nil
}

func biliAppend(result *Detail, key, title string) {
	result.Chapters = append(result.Chapters, Chapter{ID: result.Drama.ID + ":" + key, Source: "bili",
		Title: biliTitle(title), CurrentEpisode: len(result.Chapters) + 1})
}

func (source *bili) detail(ctx context.Context, id string) (Detail, error) {
	result := Detail{Chapters: []Chapter{}}
	if !strings.HasPrefix(id, "bili:") {
		return result, errors.New("B站作品标识无效")
	}
	video, err := source.view(ctx, strings.TrimPrefix(id, "bili:"))
	if err != nil {
		return result, err
	}
	result.Drama = video.drama()
	result.Drama.Description = video.Desc
	// 合集以视频号作为分集键；普通视频以视频号和分 P 号作为分集键。
	if video.Season.ID != "" && video.Owner.MID != "" {
		err = source.season(ctx, &result, video.Season.ID.text(), video.Owner.MID.text())
		if err != nil {
			return result, err
		}
	} else {
		for _, part := range video.Pages {
			if decimalID.MatchString(part.CID.text()) {
				biliAppend(&result, video.BVID+"|"+part.CID.text(), part.Part)
			}
		}
		if len(result.Chapters) == 0 && decimalID.MatchString(video.CID.text()) {
			biliAppend(&result, video.BVID+"|"+video.CID.text(), "正片")
		}
	}
	if len(result.Chapters) == 0 {
		return result, errors.New("B站没有可用分集")
	}
	result.Drama.Episodes = len(result.Chapters)
	source.cache.put(result)
	return result, nil
}

// 合集最多读取三十页，重复页和末页立即停止。
func (source *bili) season(ctx context.Context, result *Detail, season, owner string) error {
	seen := make(map[string]bool)
	for page := 1; page <= 30; page++ {
		query := url.Values{"mid": {owner}, "season_id": {season}, "page_num": {strconv.Itoa(page)}, "page_size": {"100"}, "web_location": {"1550715"}}
		var data struct {
			Meta struct {
				ID    numberText `json:"season_id"`
				Total numberText `json:"total"`
				Name  string     `json:"name"`
				Cover string     `json:"cover"`
			} `json:"meta"`
			Videos []biliVideo `json:"archives"`
		}
		err := source.get(ctx, "/x/polymer/web-space/seasons_archives_list", query, &data)
		if err != nil {
			return err
		}
		if data.Meta.ID.text() != season {
			return errors.New("B站合集与所选作品不符")
		}
		if title := biliTitle(data.Meta.Name); title != "" {
			result.Drama.Title = title
		}
		if data.Meta.Cover != "" {
			result.Drama.Cover = data.Meta.Cover
		}
		before := len(seen)
		for _, video := range data.Videos {
			if seen[video.BVID] || !biliID.MatchString(video.BVID) {
				continue
			}
			seen[video.BVID] = true
			biliAppend(result, video.BVID, video.Title)
		}
		total := data.Meta.Total.integer()
		if before == len(seen) || len(data.Videos) < 100 || (total > 0 && len(seen) >= total) {
			break
		}
	}
	return nil
}

func (source *bili) prepare(ctx context.Context, request Request) (Playback, error) {
	var result Playback
	detail, found := source.cache.get(request.Drama.ID)
	if !found {
		fresh, err := source.detail(ctx, request.Drama.ID)
		if err != nil {
			return result, err
		}
		detail = fresh
	}
	// 只从已验证的详情找分集，不接受请求里传入的链接。
	key := ""
	for _, item := range detail.Chapters {
		if item.ID == request.Chapter.ID && (request.Index == 0 || request.Index == item.CurrentEpisode) {
			key = strings.TrimPrefix(item.ID, detail.Drama.ID+":")
			break
		}
	}
	if key == "" {
		return result, errors.New("分集与B站作品不符")
	}
	bvid, cid, hasPart := strings.Cut(key, "|")
	if !hasPart {
		video, err := source.view(ctx, bvid)
		if err != nil {
			return result, err
		}
		cid = video.CID.text()
	}
	if !decimalID.MatchString(cid) {
		return result, errors.New("B站未返回分集标识")
	}
	query := url.Values{"bvid": {bvid}, "cid": {cid}, "qn": {"80"}, "fnver": {"0"}, "fnval": {"1"}, "fourk": {"1"}, "platform": {"html5"}, "high_quality": {"1"}}
	var data struct {
		Files []struct {
			URL string `json:"url"`
		} `json:"durl"`
	}
	err := source.get(ctx, "/x/player/wbi/playurl", query, &data)
	if err != nil {
		return result, err
	}
	if len(data.Files) != 1 || !validMediaURL(data.Files[0].URL) {
		return result, errors.New("没有可用的游客单文件流")
	}
	result.URL = data.Files[0].URL
	result.Headers = map[string]string{"User-Agent": webAgent, "Referer": biliReferer}
	return result, nil
}
