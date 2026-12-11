package words

import (
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"translator-service/common"

	"github.com/gin-gonic/gin"
)

// 因为Handler已经是最外层 无需抽象接口封装来支持替换数据源和Mock 直接注册给Gin路由
// 因此new方法返回的直接是结构体 而小写的私有化属性无法暴露给外部 因此此处结构体必须大写
// 但内部属性依然用小写 是为了防止外部直接修改内部状态 强制通过new方法作为唯一入口
type WordHandler struct {
	service WordService
}

// 安全创建结构体的唯一入口
func NewWordHandler(service WordService) *WordHandler {
	return &WordHandler{service: service}
}

// 模糊纠错 + 前缀即时联想
func (h *WordHandler) SearchHandler(c *gin.Context) {
	// TrimSpace 裁掉字符串开头和结尾的所有空白符号
	keyword := strings.TrimSpace(c.Query("keyword"))
	hits, err := h.service.SearchWords(c.Request.Context(), keyword)
	if err != nil {
		common.ErrorResponse(c, http.StatusBadRequest, "检索服务异常: "+err.Error())
		return
	}
	common.SuccessResponse(c, hits)
}

// 获取单词完整详情
func (h *WordHandler) DetailHandler(c *gin.Context) {
	// Param 是通过GET /api/words/apple形式传参 通过 :word 形式捕获
	word := strings.TrimSpace(c.Param("word"))
	if word == "" {
		common.ErrorResponse(c, http.StatusBadRequest, "查询单词不能为空")
		return
	}
	detail, err := h.service.GetWordDetail(c.Request.Context(), word)
	if err != nil {
		if errors.Is(err, ErrWordNotFound) {
			common.ErrorResponse(c, http.StatusNotFound, err.Error())
		} else {
			common.ErrorResponse(c, http.StatusInternalServerError, "数据库查询异常")
		}
		return
	}
	common.SuccessResponse(c, detail)
}

// 获取已存储的助记（普通 JSON 接口）
func (h *WordHandler) MnemonicDetailHandler(c *gin.Context) {
	word := strings.TrimSpace(c.Param("word"))
	if word == "" {
		common.ErrorResponse(c, http.StatusBadRequest, "查询单词不能为空")
		return
	}
	item, err := h.service.GetWordMnemonic(c.Request.Context(), word)
	if err != nil {
		common.ErrorResponse(c, http.StatusNotFound, "未找到该单词的助记内容")
		return
	}
	common.SuccessResponse(c, item)
}

// 流式推送 AI 助记（SSE 接口）
func (h *WordHandler) StreamMnemonicHandler(c *gin.Context) {
	word := strings.TrimSpace(c.Param("word"))
	if word == "" {
		common.ErrorResponse(c, http.StatusBadRequest, "查询单词不能为空")
		return
	}
	force := c.DefaultQuery("force", "false") == "true"

	// 设置 SSE 响应头
	c.Header("Content-Type", "text/event-stream")
	c.Header("Cache-Control", "no-cache")
	c.Header("Connection", "keep-alive")
	c.Header("X-Accel-Buffering", "no")

	sendSSE := func(eventType, payload string) error {
		msg, _ := json.Marshal(map[string]string{
			"event": eventType,
			"data":  payload,
		})
		_, err := c.Writer.Write([]byte("data: " + string(msg) + "\n\n"))
		if err != nil {
			return err
		}
		c.Writer.Flush()
		return nil
	}

	err := h.service.StreamMnemonic(c.Request.Context(), word, force, func(chunk string) error {
		return sendSSE("delta", chunk)
	})

	if err != nil {
		_ = sendSSE("error", err.Error())
		return
	}

	_ = sendSSE("done", "")
}
