package diagnostics

import (
	"go/ast"
	"go/parser"
	"go/token"
	"io/fs"
	"path/filepath"
	"strings"
	"testing"
)

// Source gate intentionally checks the concrete known unsafe patterns; it is
// not a claim of whole-program taint analysis. Runtime secret fixtures are
// covered separately by failure_test and existing database/recovery tests.
func TestLoggingSourceContract(t *testing.T) {
	root:=filepath.Join("..","..")
	err:=filepath.WalkDir(root,func(path string,d fs.DirEntry,err error)error{
		if err!=nil{return err}
		if d.IsDir(){if d.Name()==".git"||d.Name()=="vendor"{return filepath.SkipDir};return nil}
		if !strings.HasSuffix(path,".go")||strings.HasSuffix(path,"_test.go"){return nil}
		set:=token.NewFileSet()
		f,e:=parser.ParseFile(set,path,nil,0);if e!=nil{return e}
		ast.Inspect(f,func(n ast.Node)bool{
			switch x:=n.(type){
			case *ast.CallExpr:
				s,ok:=x.Fun.(*ast.SelectorExpr);if !ok{return true}
				pkg,ok:=s.X.(*ast.Ident)
				if ok&&pkg.Name=="diagnostics"&&s.Sel.Name=="ErrorType"{t.Errorf("%s: use ErrorAttrs, not type-only diagnostics",set.Position(x.Pos()))}
				if ok&&pkg.Name=="diagnostics"&&(s.Sel.Name=="Failure"||s.Sel.Name=="ProviderFailure"){
					indices:=[]int{0,1};if s.Sel.Name=="ProviderFailure"{indices=[]int{0,2}}
					for _,i:=range indices{if len(x.Args)<=i{continue};lit,ok:=x.Args[i].(*ast.BasicLit);if !ok||lit.Kind!=token.STRING{t.Errorf("%s: safe code/provider and description must be literal",set.Position(x.Pos()))}}
				}
				if s.Sel.Name=="Error"||s.Sel.Name=="Warn"||s.Sel.Name=="Info"||s.Sel.Name=="Debug"||s.Sel.Name=="With"{
					// Reject directly formatted err.Error() / error objects in structured logs.
					for _,arg:=range x.Args{
						if call,ok:=arg.(*ast.CallExpr);ok{if sel,ok:=call.Fun.(*ast.SelectorExpr);ok&&sel.Sel.Name=="Error"&&len(call.Args)==0{t.Errorf("%s: raw error message in logger arguments",set.Position(arg.Pos()))}}
					}
				}
			case *ast.AssignStmt:
				if filepath.Base(path)=="daily_todo_service.go"&&len(x.Lhs)==2&&len(x.Rhs)==1{
					a,aok:=x.Lhs[0].(*ast.Ident);b,bok:=x.Lhs[1].(*ast.Ident)
					if aok&&bok&&a.Name=="_"&&b.Name=="_"{if call,ok:=x.Rhs[0].(*ast.CallExpr);ok{if sel,ok:=call.Fun.(*ast.SelectorExpr);ok&&sel.Sel.Name=="Run"{t.Errorf("%s: discarded synchronization result",set.Position(x.Pos()))}}}
				}
			}
			return true
		})
		return nil
	})
	if err!=nil{t.Fatal(err)}
}
