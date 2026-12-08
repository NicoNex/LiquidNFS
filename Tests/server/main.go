// NFSv3 server for the tests: loopback only, serving a fresh temporary folder (or the one given).
package main

import (
	"log"
	"net"
	"os"
	"time"

	"github.com/go-git/go-billy/v5"
	"github.com/go-git/go-billy/v5/osfs"
	nfs "github.com/willscott/go-nfs"
	"github.com/willscott/go-nfs/helpers"
)

// Adds the attribute changes osfs lacks, which clients make when they create a file.
type folder struct{ billy.Filesystem }

func (f folder) at(name string) string                     { return f.Join(f.Root(), name) }
func (f folder) Chmod(name string, mode os.FileMode) error { return os.Chmod(f.at(name), mode) }
func (f folder) Lchown(name string, uid, gid int) error    { return nil }
func (f folder) Chown(name string, uid, gid int) error     { return nil }

// NFS servers leave following links to the client.
func (f folder) Stat(name string) (os.FileInfo, error) { return f.Lstat(name) }

func (f folder) Chtimes(name string, a, m time.Time) error { return os.Chtimes(f.at(name), a, m) }

func main() {
	dir := ""
	if len(os.Args) > 2 {
		dir = os.Args[2]
	} else if tmp, err := os.MkdirTemp("", "liquidnfs"); err != nil {
		log.Fatal(err)
	} else {
		dir = tmp
	}
	listener, err := net.Listen("tcp", "127.0.0.1:"+os.Args[1])
	if err != nil {
		log.Fatal(err)
	}
	log.Println("serving", dir, "on", listener.Addr())
	log.Fatal(nfs.Serve(listener, helpers.NewCachingHandler(helpers.NewNullAuthHandler(folder{osfs.New(dir)}), 1024)))
}
