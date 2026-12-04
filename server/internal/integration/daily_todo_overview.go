package integration

import (
	"context"
	"encoding/json"

	"gorm.io/gorm"
	"slowlight/internal/model"
)

// DailyTodoOverview contains only display facts. It does not expose credentials,
// row titles, executable digests or a remote permission decision.
type DailyTodoOverview struct {
	TableName string `json:"table_name"`
	HabitCount int `json:"habit_count"`
	WindowDays int `json:"window_days"`
	State string `json:"state"`
	ProblemCount int `json:"problem_count"`
}

func DailyTodoSavedOverview(t model.DailyTodoTarget, unresolved int64) (DailyTodoOverview,error) {
	var c DailyTodoConfig
	if err:=json.Unmarshal([]byte(t.ConfigJSON),&c);err!=nil{return DailyTodoOverview{},err}
	var display struct { TableName string `json:"table_name"` }
	_ = json.Unmarshal([]byte(t.DisplayJSON),&display)
	var preview struct {
		State string `json:"state"`
		Count int `json:"count"`
		Revision uint64 `json:"revision"`
	}
	_ = json.Unmarshal([]byte(t.PreviewJSON),&preview)
	o:=DailyTodoOverview{TableName:display.TableName,HabitCount:len(c.Habits),WindowDays:c.WindowDays,State:"saved"}
	switch {
	case t.RunToken!="": o.State="busy"
	case unresolved>0: o.State="unknown"
	case preview.Revision==t.Revision && preview.State!="":
		o.State=preview.State
		if preview.State=="blocked"{o.ProblemCount=preview.Count}
	case t.LastResult=="partial"||t.LastResult=="failed":o.State="partial"
	case t.ManualVerified&&t.LastResult=="confirmed":o.State="confirmed"
	}
	return o,nil
}

func DailyTodoSavedOverviews(ctx context.Context,db *gorm.DB,userID uint)([]DailyTodoOverview,error){
	var targets []model.DailyTodoTarget
	if err:=db.WithContext(ctx).Where("user_id = ?",userID).Order("id").Find(&targets).Error;err!=nil{return nil,err}
	out:=make([]DailyTodoOverview,0,len(targets))
	for _,t:=range targets{
		var unresolved int64
		if err:=db.WithContext(ctx).Model(&model.DailyTodoAttempt{}).Where("target_id = ? AND state IN ?",t.ID,[]string{DailyTodoPendingAttempt,DailyTodoUnknown}).Count(&unresolved).Error;err!=nil{return nil,err}
		item,err:=DailyTodoSavedOverview(t,unresolved);if err!=nil{return nil,err}
		out=append(out,item)
	}
	return out,nil
}
