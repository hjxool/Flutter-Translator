package words

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

type AIService interface {
	StreamMnemonic(ctx context.Context, word string, onDelta func(delta string) error) (string, string, error)
}

type deepSeekService struct {
	apiKey          string
	baseURL         string
	model           string
	reasoningEffort string
	httpClient      *http.Client
}

func NewDeepSeekService() AIService {
	apiKey := strings.TrimSpace(os.Getenv("DEEPSEEK_API_KEY"))

	baseURL := strings.TrimSpace(os.Getenv("DEEPSEEK_BASE_URL"))
	if baseURL == "" {
		baseURL = "https://api.deepseek.com"
	}
	// 去掉末尾的 /，避免拼接时出现 //
	baseURL = strings.TrimRight(baseURL, "/")

	model := strings.TrimSpace(os.Getenv("DEEPSEEK_MODEL"))
	if model == "" {
		model = "deepseek-v4.1-flash"
	}

	reasoningEffort := strings.TrimSpace(os.Getenv("DEEPSEEK_REASONING_EFFORT"))
	if reasoningEffort == "" {
		reasoningEffort = "low"
	}

	return &deepSeekService{
		apiKey:          apiKey,
		baseURL:         baseURL,
		model:           model,
		reasoningEffort: reasoningEffort,
		httpClient: &http.Client{
			Timeout: 60 * time.Second,
		},
	}
}

// 对应 DeepSeek 流式返回的每个 JSON 数据块的结构
type chatStreamChunk struct {
	// choices 数组，通常只有一个元素
	Choices []struct {
		// delta：本次增量内容
		Delta struct {
			Content          string `json:"content"`           // 正式回答的文字片段
			ReasoningContent string `json:"reasoning_content"` // 推理过程的文字片段
		} `json:"delta"`
		// 结束原因；用指针是因为中途为 null
		FinishReason *string `json:"finish_reason"`
	} `json:"choices"`
}

func (s *deepSeekService) StreamMnemonic(ctx context.Context, word string, onDelta func(delta string) error) (string, string, error) {
	if s.apiKey == "" {
		// 没配置密钥 不发请求
		return "", "", errors.New("DEEPSEEK_API_KEY 未配置，请在后端服务目录的 .env 文件中配置并在 docker-compose 注入")
	}

	systemPrompt := `你是一位精通词源学与记忆心理学的英语教学专家。
请为用户查询的英文单词提供生动、高效的记忆方案。

严格遵守以下输出要求：
1. 输出结构：仅输出以下三个模块，每个模块单独成段，采用 "[标题]：内容" 的格式输出，严禁添加数字序号列表：
   [词根词缀]：解析词根或词缀的来历与构成逻辑（如无明显词根词缀，则说明构词规律或关联派生词）。
   [趣味巧记]：利用形象联想、生活场景或趣味谐音口诀帮助快速记忆。
   [场景例句]：给出 1 句地道生动的英文情境例句及其中文翻译。
2. 格式与排版禁令：
   - 严禁在开头重复该单词、音标、词性或常规中文释义（界面上方已有展示，直奔助记主题）。
   - 严禁包含任何 Emoji 表情符号（如 💡、🧠、📖 等）。
   - 严禁使用中文括号【】，模块标题统一使用英文方括号 [标题]：。
   - 严禁使用任何 Markdown 加粗语法（绝对不能出现 ** 或 * 等符号），输出纯净自然的文本。
3. 篇幅控制：总字数控制在 150-200 字，语言简炼通俗。`
	// reqPayload 和 chatStreamChunk 都是依照 DeepSeek 要求的格式设置
	reqPayload := map[string]any{
		"model": s.model,
		"messages": []map[string]string{
			{"role": "system", "content": systemPrompt},
			{"role": "user", "content": fmt.Sprintf("请为单词 \"%s\" 提供助记方案，直接以 [词根词缀]：开头，纯文本输出", word)},
		},
		"temperature":      0.7,               // 随机性，越高越有创意
		"stream":           true,              // 开启流式输出
		"reasoning_effort": s.reasoningEffort, // 推理强度
	}
	// 把字典转成 JSON
	bodyBytes, err := json.Marshal(reqPayload)
	if err != nil {
		return "", "", fmt.Errorf("序列化请求体失败: %w", err)
	}

	endpoint := s.baseURL + "/chat/completions"
	// 创建带 ctx 的 POST 请求，ctx 被取消时请求也会中止
	// 而且http.Post这些无法设置自定义请求头
	// NewRequestWithContext：返回http.Request请求对象 包含方法、地址、请求头、请求体和上下文等
	// ctx：请求上下文，控制超时或取消信号
	// http.MethodPost：即POST方法 表示向接口提交数据
	// endpoint：请求地址
	// bytes.NewReader(bodyBytes)：要求io.Reader类型 bytes.NewReader除了包装io.Reader 还在内部维护了一个读取位置指针能一段一段把字节流写进TCP连接 甚至在需要重读时重置读取位置
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, endpoint, bytes.NewReader(bodyBytes))
	if err != nil {
		return "", "", fmt.Errorf("创建请求失败: %w", err)
	}
	// Content-Type：我发出的/返回的数据是什么格式
	req.Header.Set("Content-Type", "application/json")
	// Accept：我希望收到什么格式
	req.Header.Set("Accept", "text/event-stream")
	req.Header.Set("Authorization", "Bearer "+s.apiKey)
	// http.Client：负责发送请求
	resp, err := s.httpClient.Do(req)
	if err != nil {
		return "", "", fmt.Errorf("请求 DeepSeek API 失败: %w", err)
	}
	// 函数结束时关闭响应体，防止资源泄漏
	// resp.Body：网络数据流管道 类型为io.ReadCloser 代表网络连接资源 读完或出错必须关闭 否则连接不会释放 导致连接泄漏
	// 刚拿到resp时只是刚返回了响应头 正文数据还在不断传输
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		// io.ReadAll：用于一次性读取io.Reader数据 返回[]byte, error
		respBytes, _ := io.ReadAll(resp.Body)
		return "", "", fmt.Errorf("DeepSeek 接口异常 (HTTP %d): %s", resp.StatusCode, string(respBytes))
	}
	// bufio.NewReader：内存中开辟缓存区 缓存流数据 后续代码直接从内存中取数据 减少系统调用次数
	// io.Reader只有基础的Read([]byte)方法 用了bufio.NewReader后才能用ReadString逐行解析流数据
	reader := bufio.NewReader(resp.Body)
	// go中string是不可变的 每次拼接都会重新分配内存 而用strings.Builder则通过[]byte切片
	// 只要切片还有剩余空间就能直接往后写入 减少重新分配内存次数
	var fullContent strings.Builder
	// 循环持续读取流，直到结束
	for {
		// 读到换行符为止
		line, readErr := reader.ReadString('\n')
		// 出现非 EOF 的错误才算真正异常；EOF 表示流正常读完
		if readErr != nil && readErr != io.EOF {
			// 返回已收到的部分内容和错误
			return fullContent.String(), s.model, fmt.Errorf("读取流异常: %w", readErr)
		}

		trimmed := strings.TrimSpace(line)
		// SSE 的数据行都以 "data:" 开头
		if strings.HasPrefix(trimmed, "data:") {
			// 去掉前缀取出 JSON 内容
			data := strings.TrimSpace(strings.TrimPrefix(trimmed, "data:"))
			// OpenAI接口约定结束标记
			if data == "[DONE]" {
				break
			}

			var chunk chatStreamChunk
			// 把 JSON 解析进 chunk
			if err := json.Unmarshal([]byte(data), &chunk); err == nil {
				if len(chunk.Choices) > 0 {
					delta := chunk.Choices[0].Delta.Content
					if delta != "" {
						// WriteString：追加写入strings.Builder
						fullContent.WriteString(delta)
						if onDelta != nil {
							// 如果传了回调 把文字实时交给调用方
							if err := onDelta(delta); err != nil {
								// 客户端断开连接或写入失败
								return fullContent.String(), s.model, err
							}
						}
					}
				}
			}
		}

		if readErr == io.EOF {
			// 流已读完（最后一行可能没有换行，所以处理完再判断）
			break
		}
	}

	return fullContent.String(), s.model, nil
}
