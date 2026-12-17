// 用标准 HTTP 文件服务提供构建产物与实测媒体，支持断点续传。
package main

import (
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

type pacedWriter struct{ http.ResponseWriter }

func (w pacedWriter) Write(data []byte) (int, error) {
	time.Sleep(time.Second * time.Duration(len(data)) / (640 * 1024))
	return w.ResponseWriter.Write(data)
}

func main() {
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		log.Fatal(err)
	}
	fmt.Printf("http://%s\n", listener.Addr())
	files := http.NewServeMux()
	files.Handle("/", http.FileServer(http.Dir(os.Args[1])))
	// 限定本地媒体文件的发送速度，留出暂停和重开所需的操作时间。
	files.HandleFunc("/trailer.mp4", func(w http.ResponseWriter, r *http.Request) {
		http.ServeFile(pacedWriter{w}, r, filepath.Join(os.Args[1], "trailer.mp4"))
	})
	server := &http.Server{
		Handler:           files,
		ReadHeaderTimeout: 5 * time.Second,
	}
	log.Fatal(server.Serve(listener))
}
