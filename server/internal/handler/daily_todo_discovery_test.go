package handler

import "testing"

func TestDailyTodoDiscoveryFromLink(t *testing.T) {
	for _, tc := range []struct{link,app,table string}{
		{"https://team.feishu.cn/base/baseA","baseA",""},
		{"https://team.feishu.cn/base/baseA?view=vew1","baseA",""},
		{"https://team.feishu.cn/base/baseA?table=tblB&view=vew1","baseA","tblB"},
	} {
		app,table,err:=dailyTodoDiscoveryFromLink(tc.link)
		if err!=nil||app!=tc.app||table!=tc.table{t.Fatal(tc,app,table,err)}
		_,_,err=dailyTodoTargetFromLink(tc.link)
		if (err!=nil)!=(tc.table==""){t.Fatal("save must require an explicit table",tc,err)}
	}
	for _, link:= range []string{
		"http://feishu.cn/base/baseA",
		"https://evil-feishu.cn/base/baseA",
		"https://user@feishu.cn/base/baseA",
		"https://feishu.cn/base/baseA?table=",
		"https://feishu.cn/base/baseA?table=tbl1&table=tbl2",
		"https://feishu.cn/base/baseA?table=tbl%2F1",
		"https://feishu.cn/base/baseA?table=%ZZ",
		"https://feishu.cn/wiki/wikiA",
	} {
		if _,_,err:=dailyTodoDiscoveryFromLink(link);err==nil{t.Fatal("invalid discovery link accepted",link)}
	}
}
