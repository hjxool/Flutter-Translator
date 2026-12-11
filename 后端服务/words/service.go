package words

import (
	"context"
	"errors"
	"strings"

	"gorm.io/gorm"
)

// 领域通用错误枚举
var (
	ErrWordNotFound = errors.New("未找到该单词释义")
)

type WordService interface {
	// 搜索单词
	SearchWords(ctx context.Context, query string) (any, error)
	// 获取单词详情
	GetWordDetail(ctx context.Context, word string) (*Word, error)
	// 查询单词助记内容
	GetWordMnemonic(ctx context.Context, word string) (*WordMnemonic, error)
	// 生成助记内容
	StreamMnemonic(ctx context.Context, word string, force bool, onChunk func(chunk string) error) error
}

type wordSev struct {
	wordRepo   WordRepository
	searchRepo SearchRepository
	aiService  AIService
}

func NewWordService(wordRepo WordRepository, searchRepo SearchRepository, aiService AIService) WordService {
	return &wordSev{
		wordRepo:   wordRepo,
		searchRepo: searchRepo,
		aiService:  aiService,
	}
}

// 搜索建议联想（默认取前 20 条）
func (s *wordSev) SearchWords(ctx context.Context, query string) (any, error) {
	if query == "" {
		return []any{}, nil
	}
	return s.searchRepo.Search(ctx, query, 20)
}

// 获取指定单词的完整词典详情
func (s *wordSev) GetWordDetail(ctx context.Context, word string) (*Word, error) {
	item, err := s.wordRepo.FindByWord(ctx, word)
	if err != nil {
		if errors.Is(err, gorm.ErrRecordNotFound) {
			return nil, ErrWordNotFound
		}
		return nil, err
	}
	return item, nil
}

// 获取已缓存的助记信息
func (s *wordSev) GetWordMnemonic(ctx context.Context, word string) (*WordMnemonic, error) {
	cleanWord := strings.TrimSpace(word)
	if cleanWord == "" {
		return nil, errors.New("单词不能为空")
	}
	return s.wordRepo.FindMnemonicByWord(ctx, cleanWord)
}

// 流式生成或读取 AI 助记
func (s *wordSev) StreamMnemonic(ctx context.Context, word string, force bool, onChunk func(chunk string) error) error {
	cleanWord := strings.TrimSpace(word)
	if cleanWord == "" {
		return errors.New("单词不能为空")
	}

	// 1. 若非强制刷新，优先检查 SQLite 缓存
	if !force {
		cached, err := s.wordRepo.FindMnemonicByWord(ctx, cleanWord)
		if err == nil && cached != nil && cached.Content != "" {
			// 缓存命中：直接单次推送全文返回
			return onChunk(cached.Content)
		}
	}

	// 2. 缓存未命中或强制刷新：调用 DeepSeek 接口流式生成
	fullContent, modelUsed, err := s.aiService.StreamMnemonic(ctx, cleanWord, onChunk)
	if err != nil {
		// AI调用过程出错
		return err
	}

	// 3. 生成完成后，写入或更新 SQLite 持久化缓存
	if strings.TrimSpace(fullContent) != "" {
		_ = s.wordRepo.SaveMnemonic(ctx, &WordMnemonic{
			Word:    cleanWord,
			Content: fullContent,
			Model:   modelUsed,
		})
	}

	return nil
}
