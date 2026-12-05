package handler

import (
	"time"
	"encoding/json"
	"errors"

	"github.com/gin-gonic/gin"
	"gorm.io/gorm"

	"slowlight/internal/model"
)

const recordSyncOverlap = 10 * time.Minute
const recordSyncVersion = 1
const recordSyncPageSize = 16
const recordSyncPageBytes = 8 << 20
var errRecordSyncCapacity = errors.New("record sync page capacity exceeded")

type recordSyncPage struct {
	Table string `json:"table"`
	NextAfterID *uint `json:"next_after_id"`
}
type recordSyncPageRequest struct {
	Table string
	AfterID uint
	Until *time.Time
}

type recordSyncLink struct {
	model.RecordLink
	Available bool `json:"available"`
}
type recordSyncDomain struct {
	Version int `json:"version"`
	AccountID uint `json:"account_id"`
	ServerTime time.Time `json:"server_time"`
	Full bool `json:"full"`
	Page *recordSyncPage `json:"page,omitempty"`
	Types []model.RecordType `json:"record_types"`
	Sources []model.RecordSource `json:"record_sources"`
	Outputs []gin.H `json:"output_records"`
	Summaries []gin.H `json:"summary_records"`
	Keys []model.RecordExternalKey `json:"record_external_keys"`
	Links []recordSyncLink `json:"record_links"`
}

// Opt-in extension of the existing changes route. A separate cursor supports
// an initial full load even when the legacy cursor is years ahead. Account
// locking serializes the record writers; the overlap and periodic full
// reconciliation additionally cover delayed legacy commits/backdated imports.
func loadRecordSyncDomain(db *gorm.DB,userID uint,since *time.Time)(recordSyncDomain,error){
	return loadRecordSyncPage(db,userID,since,nil)
}

func loadRecordSyncPage(db *gorm.DB,userID uint,since *time.Time,page *recordSyncPageRequest)(recordSyncDomain,error){
	d:=recordSyncDomain{
		Version:recordSyncVersion,AccountID:userID,Full:since==nil,
		Types:[]model.RecordType{},Sources:[]model.RecordSource{},
		Outputs:[]gin.H{},Summaries:[]gin.H{},Keys:[]model.RecordExternalKey{},Links:[]recordSyncLink{},
	}
	err:=recordTransaction(db,userID,func(tx *gorm.DB,_ *time.Location)error{
		d.ServerTime=time.Now().UTC().Truncate(time.Microsecond)
		if page!=nil {
			if page.Until!=nil {
				if page.Until.After(d.ServerTime){return errRecordInput}
				d.ServerTime=*page.Until
			}
			d.Page=&recordSyncPage{Table:page.Table}
		}
		if since!=nil&&since.After(d.ServerTime){return errRecordInput}
		window:=func(q *gorm.DB)*gorm.DB{
			q=q.Where("user_id = ?",userID)
			if since!=nil{q=q.Where("updated_at >= ?",since.Add(-recordSyncOverlap))}
			// Do not exclude future-dated historical rows permanently.
			return q
		}
		pageQuery:=func(q *gorm.DB)*gorm.DB{
			q=window(q).Order("id")
			if page!=nil {q=q.Where("id > ?",page.AfterID).Limit(recordSyncPageSize+1)}else{q=q.Limit(65)}
			return q
		}
		if page==nil||page.Table=="record_types"{
			if err:=pageQuery(tx.Model(&model.RecordType{})).Find(&d.Types).Error;err!=nil{return err}
			if page==nil&&len(d.Types)>64{return errRecordSyncCapacity}
			if page!=nil&&len(d.Types)>recordSyncPageSize{
				d.Types=d.Types[:recordSyncPageSize];id:=d.Types[len(d.Types)-1].ID;d.Page.NextAfterID=&id
			}
		}
		if page==nil||page.Table=="record_sources"{
			if err:=pageQuery(tx.Model(&model.RecordSource{})).Find(&d.Sources).Error;err!=nil{return err}
			if page==nil&&len(d.Sources)>64{return errRecordSyncCapacity}
			if page!=nil&&len(d.Sources)>recordSyncPageSize{
				d.Sources=d.Sources[:recordSyncPageSize];id:=d.Sources[len(d.Sources)-1].ID;d.Page.NextAfterID=&id
			}
		}
		for _,kind:=range []string{model.RecordKindOutput,model.RecordKindSummary}{
			spec,_:=recordSpecFor(kind)
			if page!=nil&&page.Table!=spec.table{continue}
			var rows []recordRow
			if err:=pageQuery(tx.Table(spec.table)).Find(&rows).Error;err!=nil{return err}
			if page==nil&&len(rows)>64{return errRecordSyncCapacity}
			if page!=nil&&len(rows)>recordSyncPageSize{
				rows=rows[:recordSyncPageSize];id:=rows[len(rows)-1].ID;d.Page.NextAfterID=&id
			}
			if len(rows)==0{continue}
			ids:=window(tx.Table(spec.table)).Select("id")
			if page!=nil{ ids=ids.Where("id > ? AND id <= ?",page.AfterID,rows[len(rows)-1].ID) }
			var tags []struct{RecordID,TagID uint}
			if err:=tx.Table(spec.tags+" AS l").Select("l.record_id,l.tag_id").Joins("JOIN tags t ON t.id=l.tag_id").
				Where("l.record_id IN (?) AND t.user_id = ? AND t.deleted_at IS NULL",ids,userID).
				Order("l.record_id,l.tag_id").Scan(&tags).Error;err!=nil{return err}
			tagMap:=map[uint][]uint{}
			for _,tag:=range tags{tagMap[tag.RecordID]=append(tagMap[tag.RecordID],tag.TagID)}
			var keys []model.RecordExternalKey
			if err:=tx.Unscoped().Where("user_id = ? AND kind = ? AND record_id IN (?)",userID,kind,ids).
				Order("source_id,external_id").Find(&keys).Error;err!=nil{return err}
			keyMap:=map[uint]model.RecordExternalKey{}
			for _,key:=range keys{
				if _,exists:=keyMap[key.RecordID];exists{return errRecordConflict}
				keyMap[key.RecordID]=key
			}
			for _,row:=range rows{
				key,exists:=keyMap[row.ID]
				if (row.SourceID!=nil)!=exists||(row.ExternalID!=nil)!=exists{return errRecordConflict}
				if exists&&(*row.SourceID!=key.SourceID||*row.ExternalID!=key.ExternalID||
					(row.DeletedAt!=nil)!=key.DeletedAt.Valid){return errRecordConflict}
				row.TagIDs=tagMap[row.ID]
				receipt:=recordReceipt(kind,row)
				if kind==model.RecordKindOutput{d.Outputs=append(d.Outputs,receipt)}else{d.Summaries=append(d.Summaries,receipt)}
			}
			d.Keys=append(d.Keys,keys...)
			var links []model.RecordLink
			if err:=tx.Where("user_id = ? AND record_kind = ? AND record_id IN (?)",userID,kind,ids).
				Order("record_id,target_kind,target_id").Find(&links).Error;err!=nil{return err}
			// Target availability can change independently of record revisions.
			// Resolve by existing target catalog in three batched queries.
			available:=map[externalRecordLink]bool{}
			for _,targetKind:=range []string{"task","habit","session"}{
				targetIDs:=tx.Model(&model.RecordLink{}).Select("target_id").Where("user_id = ? AND record_kind = ? AND target_kind = ? AND record_id IN (?)",userID,kind,targetKind,ids)
				targetSpec,err:=recordTargetSpec(targetKind);if err!=nil{return err}
				q:=tx.Table(targetSpec.table).Where("user_id = ? AND id IN (?)",userID,targetIDs)
				if targetSpec.hasSoftDelete{q=q.Where("deleted_at IS NULL")}
				var found []uint
				if err:=q.Pluck("id",&found).Error;err!=nil{return err}
				for _,id:=range found{available[externalRecordLink{Kind:targetKind,ID:id}]=true}
			}
			for _,link:=range links{
				d.Links=append(d.Links,recordSyncLink{RecordLink:link,Available:available[externalRecordLink{Kind:link.TargetKind,ID:link.TargetID}]})
			}
		}
		return nil
	})
	if err!=nil{return recordSyncDomain{},err}
	if page==nil {
		encoded,e:=json.Marshal(d);if e!=nil{return recordSyncDomain{},e}
		if len(encoded)>recordSyncPageBytes{return recordSyncDomain{},errRecordSyncCapacity}
	}
	if page!=nil {
		// A small number of very large Markdown/notes can exceed the page
		// budget. Trim complete owner graphs only, never cut an individual row.
		for {
			encoded,e:=json.Marshal(d);if e!=nil{return recordSyncDomain{},e}
			if len(encoded)<=recordSyncPageBytes{break}
			var rows *[]gin.H
			if page.Table=="output_records"{rows=&d.Outputs}else if page.Table=="summary_records"{rows=&d.Summaries}else{return recordSyncDomain{},errRecordSyncCapacity}
			if len(*rows)<2{return recordSyncDomain{},errRecordSyncCapacity}
			*rows=(*rows)[:len(*rows)/2]
			last,ok:=(*rows)[len(*rows)-1]["id"].(uint);if !ok{return recordSyncDomain{},errRecordConflict}
			d.Page.NextAfterID=&last
			keys:=d.Keys[:0];for _,key:=range d.Keys{if key.RecordID<=last{keys=append(keys,key)}};d.Keys=keys
			links:=d.Links[:0];for _,link:=range d.Links{if link.RecordID<=last{links=append(links,link)}};d.Links=links
		}
	}
	return d,nil
}
