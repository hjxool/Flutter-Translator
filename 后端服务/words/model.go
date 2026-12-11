package words

import "time"

type Word struct {
	// gorm 标签不需要与表中属性规则一一对应 但必须写明关键tag 否则gorm在组装 结构体->表 时无法正确拼装SQL指令
	ID uint `gorm:"primaryKey" json:"id"`
	// column 用于指定结构体映射到表中哪个列名 可以不写 因为gorm默认映射规则就是首字母转小写
	Word        string `gorm:"column:word" json:"word"`
	Phonetic    string `json:"phonetic"`
	Definition  string `json:"definition"`
	Translation string `json:"translation"`
	Tag         string `json:"tag"`
	Exchange    string `json:"exchange"`
}

// GORM 内部定义了 Tabler 接口 实现 Tabler 接口避免GORM内部调用时找错数据表
// 不过这里其实可以不用实现 因为默认的映射规则是 Word -> words
func (w *Word) TableName() string {
	return "words"
}

// WordMnemonic AI 助记实体模型
type WordMnemonic struct {
	ID uint `gorm:"primaryKey" json:"id"`
	// column:word：表示对应哪一列
	// uniqueIndex：给该列建立索引 查的快
	Word string `gorm:"column:word;uniqueIndex" json:"word"`
	// 助记正文
	Content string `gorm:"column:content" json:"content"`
	// 用的哪个模型
	Model string `gorm:"column:model" json:"model"`
	// gorm中CreatedAt/UpdatedAt属于内置字段 见到它们就会自动记录时间
	// 如果用自定义字段 则需要gorm:autoCreateTime/autoUpdateTime显式指定
	CreatedAt time.Time `gorm:"column:created_at" json:"created_at"`
	UpdatedAt time.Time `gorm:"column:updated_at" json:"updated_at"`
}

// gorm提供的Tabler接口 实现其TableName() string就能指定表名
func (m *WordMnemonic) TableName() string {
	return "word_mnemonics"
}
