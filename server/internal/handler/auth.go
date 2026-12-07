package handler

import (
	"errors"
	"net/http"
	"os"
	"strings"
	"time"

	"github.com/gin-gonic/gin"
	"github.com/golang-jwt/jwt/v5"
	"golang.org/x/crypto/bcrypt"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

type AuthHandler struct {
	DB *gorm.DB
}

func NewAuthHandler(db *gorm.DB) *AuthHandler {
	return &AuthHandler{DB: db}
}

type RegisterRequest struct {
	Username string `json:"username" binding:"required,min=3,max=50"`
	Email    string `json:"email" binding:"required,email"`
	Password string `json:"password" binding:"required,min=6"`
	Nickname string `json:"nickname"`
}

type LoginRequest struct {
	Username string `json:"username" binding:"required"`
	Password string `json:"password" binding:"required"`
}

type AuthResponse struct {
	Token        string     `json:"token"`
	RefreshToken string     `json:"refresh_token,omitempty"`
	User         model.User `json:"user"`
}

func (h *AuthHandler) Register(c *gin.Context) {
	var req RegisterRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}

	var existing model.User
	if h.DB.Where("username = ?", req.Username).First(&existing).RowsAffected > 0 {
		c.JSON(http.StatusConflict, gin.H{"error": "用户名已存在"})
		return
	}
	if h.DB.Where("email = ?", req.Email).First(&existing).RowsAffected > 0 {
		c.JSON(http.StatusConflict, gin.H{"error": "邮箱已注册"})
		return
	}

	hashedPassword, err := bcrypt.GenerateFromPassword([]byte(req.Password), bcrypt.DefaultCost)
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "密码加密失败"})
		return
	}

	nickname := req.Nickname
	if nickname == "" {
		nickname = req.Username
	}
	passwordEnabled := true
	user := model.User{
		PasswordLoginEnabled: &passwordEnabled,
		Username: req.Username,
		Email:    req.Email,
		Password: string(hashedPassword),
		Nickname: nickname,
	}
	// 账号与初始清单/观察标签必须同时成功，避免注册成功但首次清单缺失。
	if err := h.DB.Transaction(func(tx *gorm.DB) error {
		if err := tx.Create(&user).Error; err != nil {
			return err
		}
		return createDefaultAccountData(tx, user.ID)
	}); err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "创建用户及默认数据失败"})
		return
	}

	token, refreshToken, err := issueAuthSession(h.DB, user.ID, "password")
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "生成 token 失败"})
		return
	}
	c.JSON(http.StatusCreated, AuthResponse{Token: token, RefreshToken: refreshToken, User: user})
}

func (h *AuthHandler) Login(c *gin.Context) {
	var req LoginRequest
	if err := c.ShouldBindJSON(&req); err != nil {
		c.JSON(http.StatusBadRequest, gin.H{"error": err.Error()})
		return
	}
	var user model.User
	if err := h.DB.Where("username = ? OR email = ?", req.Username, req.Username).First(&user).Error; err != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "用户名或密码错误"})
		return
	}
	if !passwordLoginEnabled(h.DB, user) || bcrypt.CompareHashAndPassword([]byte(user.Password), []byte(req.Password)) != nil {
		c.JSON(http.StatusUnauthorized, gin.H{"error": "用户名或密码错误"})
		return
	}
	token, refreshToken, err := issueAuthSession(h.DB, user.ID, "password")
	if err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "生成 token 失败"})
		return
	}
	c.JSON(http.StatusOK, AuthResponse{Token: token, RefreshToken: refreshToken, User: user})
}

// GetLinkedProviders 返回当前 Slowlight 账号的已验证绑定状态，
// 不暴露第三方用户 ID 或 OAuth 凭据。
func (h *AuthHandler) GetLinkedProviders(c *gin.Context) {
	userID := c.GetUint("userID")
	var count int64
	if err := h.DB.Model(&model.OAuthIdentity{}).
		Where("user_id = ? AND provider = ?", userID, "github").Count(&count).Error; err != nil {
		c.JSON(http.StatusInternalServerError, gin.H{"error": "读取绑定状态失败"})
		return
	}
	c.Header("Cache-Control", "no-store")
	c.JSON(http.StatusOK, gin.H{"github": count > 0})
}

func (h *AuthHandler) GetProfile(c *gin.Context) {
	userID := c.GetUint("userID")
	var user model.User
	if err := h.DB.First(&user, userID).Error; err != nil {
		c.JSON(http.StatusNotFound, gin.H{"error": "用户不存在"})
		return
	}
	c.JSON(http.StatusOK, user)
}

func jwtSigningSecret() ([]byte, error) {
	secret := os.Getenv("JWT_SECRET")
	if secret == "" {
		return nil, errors.New("JWT_SECRET environment variable is required")
	}
	return []byte(secret), nil
}

func generateToken(userID uint) (string, error) {
	return generateTokenWithMethod(userID, "password")
}

func generateTokenWithMethod(userID uint, method string) (string, error) {
	return generateTokenWithProofTime(userID, method, time.Now().UTC())
}

// iat 是本次 Access JWT 签发时间；auth_time 是真实 GitHub 授权时间，
// Refresh Token 轮换不得延长五分钟的账号认领验证窗口。
func generateTokenWithProofTime(userID uint, method string, authTime time.Time) (string, error) {
	secret, err := jwtSigningSecret()
	if err != nil {
		return "", err
	}
	claims := jwt.MapClaims{
		"user_id": userID,
		"auth_method": method,
		"exp":     time.Now().Add(time.Hour).Unix(),
		"iat":       time.Now().Unix(),
		"auth_time": authTime.Unix(),
	}
	token := jwt.NewWithClaims(jwt.SigningMethodHS256, claims)
	return token.SignedString(secret)
}

func AuthMiddleware() gin.HandlerFunc {
	return func(c *gin.Context) {
		authHeader := c.GetHeader("Authorization")
		if authHeader == "" {
			c.JSON(http.StatusUnauthorized, gin.H{"error": "未提供认证信息"})
			c.Abort()
			return
		}
		tokenString := authHeader
		if len(authHeader) > 7 && authHeader[:7] == "Bearer " {
			tokenString = authHeader[7:]
		}
		secret, err := jwtSigningSecret()
		if err != nil {
			c.JSON(http.StatusInternalServerError, gin.H{"error": "服务端认证未配置"})
			c.Abort()
			return
		}
		token, err := jwt.Parse(
			tokenString,
			func(token *jwt.Token) (interface{}, error) {
				return secret, nil
			},
			jwt.WithValidMethods([]string{jwt.SigningMethodHS256.Alg()}),
		)
		if err != nil || !token.Valid {
			c.JSON(http.StatusUnauthorized, gin.H{"error": "无效的 token"})
			c.Abort()
			return
		}
		claims, ok := token.Claims.(jwt.MapClaims)
		if !ok {
			c.JSON(http.StatusUnauthorized, gin.H{"error": "无效的 token claims"})
			c.Abort()
			return
		}
		rawUserID, ok := claims["user_id"].(float64)
		if !ok {
			c.JSON(http.StatusUnauthorized, gin.H{"error": "无效的 token claims"})
			c.Abort()
			return
		}
		c.Set("userID", uint(rawUserID))
		if expiry, err := claims.GetExpirationTime(); err == nil && expiry != nil {
			c.Set("authExpiresAt", expiry.Time)
		}
		method, _ := claims["auth_method"].(string)
		c.Set("authMethod", strings.TrimSpace(method))
		// 旧令牌兼容 iat；新令牌必须以原始授权时间校验敏感操作。
		proofTime, ok := claims["auth_time"].(float64)
		if !ok {
			proofTime, _ = claims["iat"].(float64)
		}
		if proofTime > 0 {
			c.Set("authIssuedAt", int64(proofTime))
		}
		c.Next()
	}
}
