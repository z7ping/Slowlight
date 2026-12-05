package handler

import (
	"strings"
	"time"

	"gorm.io/gorm"

	"slowlight/internal/model"
)

type recordQuery struct {
	Start, End, Search string
	TypeID, SourceID, TagID, BeforeID uint
	Limit int
}

type recordPageItem struct {
	ID uint `json:"id"`
	TypeID uint `json:"type_id"`
	SourceID *uint `json:"source_id"`
	Title string `json:"title"`
	OccurredDate string `json:"occurred_date,omitempty"`
	OccurredAt *time.Time `json:"occurred_at,omitempty"`
	PeriodStart string `json:"period_start,omitempty"`
	PeriodEnd string `json:"period_end,omitempty"`
	RecordedAt *time.Time `json:"recorded_at,omitempty"`
	LocalRevision int `json:"local_revision"`
	SourceRevision int `json:"source_revision"`
	CreatedAt time.Time `json:"created_at"`
	UpdatedAt time.Time `json:"updated_at"`
	TagIDs []uint `json:"tag_ids" gorm:"-"`
}

type recordPage struct {
	Items []recordPageItem `json:"items"`
	NextBeforeID *uint `json:"next_before_id"`
	Total int64 `json:"total"`
}

func recordSearchPattern(value string) string {
	return "%"+strings.NewReplacer("!","!!","%","!%","_","!_").Replace(value)+"%"
}

func queryRecordPage(db *gorm.DB,userID uint,kind string,filter recordQuery)(recordPage,error){
	page:=recordPage{Items:make([]recordPageItem,0)}
	spec,err:=recordSpecFor(kind)
	if err!=nil||userID==0||filter.Limit<1||filter.Limit>100||
		(filter.Start!=""&&!recordDate(filter.Start))||(filter.End!=""&&!recordDate(filter.End))||
		(filter.Start!=""&&filter.End!=""&&filter.Start>filter.End)||!recordText(filter.Search,400){
		return page,errRecordInput
	}
	err=recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location)error{
		// Both the independent count and the page share an account-locked
		// transaction, so domain writes cannot split the returned snapshot.
		base:=func()*gorm.DB{
			q:=tx.Table(spec.table+" AS r").Where("r.user_id = ? AND r.deleted_at IS NULL",userID)
			if filter.TypeID!=0{q=q.Where("r.type_id = ?",filter.TypeID)}
			if filter.SourceID!=0{q=q.Where("r.source_id = ?",filter.SourceID)}
			if filter.TagID!=0{q=q.Where("EXISTS (SELECT 1 FROM "+spec.tags+" l JOIN tags t ON t.id=l.tag_id WHERE l.record_id=r.id AND l.tag_id=? AND t.user_id=r.user_id AND t.deleted_at IS NULL)",filter.TagID)}
			startCol,endCol:="r.occurred_date","r.occurred_date"
			if kind==model.RecordKindSummary{startCol,endCol="r.period_start","r.period_end"}
			if filter.Start!=""{q=q.Where(endCol+" >= ?",filter.Start)}
			if filter.End!=""{q=q.Where(startCol+" <= ?",filter.End)}
			if term:=strings.TrimSpace(filter.Search);term!=""{
				p:=recordSearchPattern(term)
				body:="r.description"
				if kind==model.RecordKindSummary{body="r.content_markdown"}
				q=q.Where("(r.title ILIKE ? ESCAPE '!' OR "+body+" ILIKE ? ESCAPE '!' OR EXISTS (SELECT 1 FROM record_types rt WHERE rt.id=r.type_id AND rt.user_id=r.user_id AND rt.name ILIKE ? ESCAPE '!') OR EXISTS (SELECT 1 FROM record_sources rs WHERE rs.id=r.source_id AND rs.user_id=r.user_id AND rs.name ILIKE ? ESCAPE '!') OR EXISTS (SELECT 1 FROM "+spec.tags+" l JOIN tags t ON t.id=l.tag_id WHERE l.record_id=r.id AND t.user_id=r.user_id AND t.deleted_at IS NULL AND t.name ILIKE ? ESCAPE '!'))",p,p,p,p,p)
			}
			return q
		}
		if err:=base().Count(&page.Total).Error;err!=nil{return err}
		q:=base()
		if filter.BeforeID!=0{q=q.Where("r.id < ?",filter.BeforeID)}
		cols:="r.id,r.type_id,r.source_id,r.title,r.local_revision,r.source_revision,r.created_at,r.updated_at"
		if kind==model.RecordKindOutput{cols+=",r.occurred_date,r.occurred_at"}else{cols+=",r.period_start,r.period_end,r.recorded_at"}
		if err:=q.Select(cols).Order("r.id DESC").Limit(filter.Limit+1).Find(&page.Items).Error;err!=nil{return err}
		if len(page.Items)>filter.Limit{
			page.Items=page.Items[:filter.Limit]
			id:=page.Items[len(page.Items)-1].ID
			page.NextBeforeID=&id
		}
		ids:=make([]uint,0,len(page.Items))
		for i:=range page.Items{ids=append(ids,page.Items[i].ID);page.Items[i].TagIDs=[]uint{}}
		if len(ids)==0{return nil}
		var links []struct{RecordID uint;TagID uint}
		if err:=tx.Table(spec.tags+" AS l").Select("l.record_id,l.tag_id").
			Joins("JOIN tags t ON t.id=l.tag_id").
			Where("l.record_id IN ? AND t.user_id=? AND t.deleted_at IS NULL",ids,userID).
			Order("l.record_id,l.tag_id").Scan(&links).Error;err!=nil{return err}
		byID:=map[uint][]uint{}
		for _,link:=range links{byID[link.RecordID]=append(byID[link.RecordID],link.TagID)}
		for i:=range page.Items{if tags:=byID[page.Items[i].ID];tags!=nil{page.Items[i].TagIDs=tags}}
		return nil
	})
	if err!=nil{return recordPage{},err}
	return page,nil
}
